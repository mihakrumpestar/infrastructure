{
  config,
  lib,
  pkgs,
  ...
}:
let
  r = config.my.router;
  primary = r.node == "router-01";
  peer = if primary then "router-02" else "router-01";
  zones = builtins.attrValues r.zones;
  election = lib.findFirst (z: z.vlan == null) (lib.findFirst (z: z.management) null zones) zones;
  segments = zones ++ map (uplink: uplink // { interface = r.wan; }) r.paths;
  localAddresses = [
    "0.0.0.0"
    "127.0.0.0/8"
    "255.255.255.255"
    r.sync.subnet
  ]
  ++ lib.concatMap (s: builtins.attrValues s.addresses ++ [ s.vip ]) segments;

  # Userspace Address Ignore checks the ORIGINAL src/dst, not the reply
  # dst (the WAN VIP for SNAT). Keep both TCP and UDP and their NAT marks.
  replication = pkgs.writeText "conntrackd.conf" ''
    Sync {
      Mode FTFW {
        DisableExternalCache Off
        StartupResync On
        PurgeTimeout 5
      }
      UDP {
        IPv4_address ${r.sync.addresses.${r.node}}
        IPv4_Destination_Address ${r.sync.addresses.${peer}}
        Interface ${r.sync.interface}
        Port 3780
        Checksum on
      }
    }
    General {
      Systemd on
      Syslog on
      LockFile /run/conntrackd/lock
      UNIX {
        Path /run/conntrackd/control
      }
      NetlinkBufferSize 2097152
      NetlinkBufferSizeMaxGrowth 8388608
      Filter From Userspace {
        Protocol Accept {
          TCP
          UDP
        }
        Address Ignore {
          ${lib.concatMapStringsSep "\n" (ip: "IPv4_address ${ip}") localAddresses}
        }
      }
    }
  '';
  checkAddresses =
    getIP:
    lib.concatMapStringsSep "\n" (s: ''
      test -n "$(${pkgs.iproute2}/bin/ip -4 -o address show dev ${s.interface} to ${getIP s}/32)" || return 1
    '') segments;
  healthy = pkgs.writeShellScript "router-local-health" ''
    healthy() {
      # A zero-weight track script puts this instance in FAULT, even if
      # there is no peer advertising. Do not retry elections while latched.
      test ! -f /run/router-ha/degraded || return 1
      test "$(</proc/sys/net/ipv4/ip_forward)" = 1 || return 1
      ${checkAddresses (s: s.addresses.${r.node})}
    }
    healthy
  '';

  # Keepalived notifications are asynchronous. Recheck actual ownership
  # under one lock, including when conntrackd restarts without a VRRP event.
  role = pkgs.writeShellScript "router-ha-transition" ''
    set -euo pipefail
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.util-linux
        pkgs.conntrack-tools
        pkgs.gawk
      ]
    }
    cd /run/router-ha
    umask 077
    exec 9>transition.lock
    if [[ $1 == reconcile ]]; then
      flock -n 9 || exit 0
      [[ -f master && ! -f ready && ! -f degraded ]] || exit 0
    else
      flock -w 30 9
    fi
    owner() {
      ${checkAddresses (s: s.vip)}
    }
    syncctl() {
      timeout -k 1 4 conntrackd -C ${replication} "$@"
    }

    # The boot-local fault latch must survive demotion and service restarts.
    # After repairing import and checking the peer owns the VIPs and forwards,
    # reset only this node: systemctl stop keepalived && rm /run/router-ha/degraded \
    #   && systemctl start keepalived
    reset() {
      rm -f ready master verified attempts attempts.tmp expected expected.tmp
    }
    if [[ $1 == stopped ]]; then
      reset
      exit 0
    fi
    if ! owner; then
      [[ $1 != reconcile ]] || exit 0
      reset
      # 1.4.9's -t schedules nl_flush_conntrack_table_selective, which
      # applies the userspace filter above. A new commit cancels the timer.
      # Don't delete entries via conntrack -D: that replicates the deletes.
      syncctl -t
      syncctl -n
      exit 0
    fi

    [[ ! -f degraded ]] || exit 0
    tries=0
    read -r uptime _ </proc/uptime
    now=''${uptime%.*}
    case "$1" in
      startup)
        # Never restart a healthy daemon just because promotion is pending.
        # An already verified master's kernel remains authoritative.
        if [[ -f verified ]]; then
          syncctl -R
          syncctl -B
        fi
        exit 0
        ;;
      master)
        reset
        touch master
        ;;
      reconcile)
        # A lost permit alone must not replace live flows or flush caches.
        if [[ -f verified ]]; then
          install -m 0644 /dev/null ready
          exit 0
        fi
        if [[ -s attempts ]]; then
          read -r tries next < attempts
          if (( tries >= 4 )); then
            touch degraded
            echo "Router state import exhausted three retries; withdrawing VIPs until operator reset" >&2
            exit 1
          fi
          (( now >= next )) || exit 0
        fi
        ;;
      *) exit 0 ;; # Late demotion notification after ownership returned.
    esac

    # Space the three retries by 3, 6 and 12 seconds of uptime. Record
    # each start before doing any work, including attempts killed by timeout.
    # Never sleep under the transition lock: demotion must be able to run.
    echo "$((tries + 1)) $((now + (3 << tries)))" > attempts.tmp
    mv attempts.tmp attempts

    # Keep the original snapshot across retries, even if a failed refresh
    # or daemon restart already emptied the external cache.
    if [[ ! -f expected ]]; then
      syncctl -e > expected.tmp
      mv expected.tmp expected
    fi
    syncctl -c ct
    # -c reports control socket success even on individual import errors.
    # Require each cached marked original tuple, mark and matching SNAT VIP
    # in the kernel. 1.4.9 stores translated ports in ATTR_SNAT_PORT, not
    # the reply tuple printed by -e/-e -x. Only an end-to-end transfer can
    # verify port continuity here; the original sport is not a substitute.
    timeout -k 1 4 conntrack -L -f ipv4 | awk '
      BEGIN {
        ${lib.concatMapStringsSep "\n" (
          p: ''vip["mark=${toString p.table}"] = "dst=${p.vip}"''
        ) r.paths}
      }
      / mark=/ {
        tuple = $1
        mark = reply = ""
        n = 0
        for (i = 2; i <= NF; i++) {
          if ($i ~ /^(src|dst|sport|dport)=/ && ++n <= 4) tuple = tuple " " $i
          if ($i ~ /^mark=/) mark = $i
          if ($i ~ /^dst=/) reply = $i
        }
        if (!(mark in vip)) next
        key = tuple " " mark
        if (FILENAME == ARGV[1]) needed[key] = 1
        else if (reply == vip[mark]) delete needed[key]
      }
      END { if (length(needed)) { print "incomplete conntrack import:", length(needed); exit 1 } }
    ' expected -
    syncctl -f
    syncctl -R
    syncctl -B
    owner
    touch verified
    rm -f attempts expected
    install -m 0644 /dev/null ready
  '';
in
{
  config = lib.mkIf (r.mode == "ha" && r.sync != null) {
    boot.kernelModules = [ "nf_conntrack_netlink" ];
    environment.systemPackages = [ pkgs.conntrack-tools ];
    environment.etc."conntrackd/conntrackd.conf".source = replication;
    systemd.tmpfiles.rules = [ "d /run/router-ha 0755 root root -" ];
    systemd.services.conntrackd = {
      description = "Router forwarding state replication";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "notify";
        RuntimeDirectory = "conntrackd";
        RuntimeDirectoryMode = "0700";
        ExecStartPre = pkgs.writeShellScript "router-wait-sync" ''
          until test -n "$(${pkgs.iproute2}/bin/ip -4 -o address show dev ${r.sync.interface} to ${r.sync.addresses.${r.node}}/32 2>/dev/null)"; do
            (( SECONDS < 15 )) || exit 1
            ${pkgs.coreutils}/bin/sleep 0.2
          done
        '';
        ExecStart = "${pkgs.conntrack-tools}/bin/conntrackd -C ${replication}";
        ExecStartPost = "${role} startup";
        Restart = "always";
        RestartSec = "3s";
        WatchdogSec = "30s";
      };
    };

    # A failed notify script is not retried by Keepalived. Reconcile only
    # the current ownership epoch. Only exhaustion faults the election.
    systemd.timers.router-ha-reconcile = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* *:*:00/3";
        AccuracySec = "250ms";
      };
    };
    systemd.services.router-ha-reconcile = {
      description = "Reconcile a pending router state import";
      unitConfig.ConditionPathExists = [
        "/run/router-ha/master"
        "!/run/router-ha/ready"
        "!/run/router-ha/degraded"
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${role} reconcile";
        TimeoutStartSec = "35s";
      };
    };
    systemd.services.keepalived.serviceConfig.ExecStopPost = "${role} stopped";
    services.keepalived = {
      enable = true;
      enableScriptSecurity = true;
      openFirewall = false;
      vrrpScripts.local_network = {
        script = toString healthy;
        user = "nobody";
        interval = 1;
        timeout = 1;
        rise = 2;
        fall = 1;
        weight = 0;
        extraConfig = "init_fail";
      };
      # One instance owns every address. Loss of replication or shared
      # upstream reachability is not a reason to elect another owner.
      vrrpInstances.router = {
        inherit (election) interface;
        state = "BACKUP";
        noPreempt = true;
        priority = if primary then 150 else 100;
        virtualRouterId = 51;
        unicastSrcIp = election.addresses.${r.node};
        unicastPeers = [ election.addresses.${peer} ];
        trackInterfaces = builtins.filter (i: i != election.interface) (
          lib.unique (
            [
              r.lan
              r.wan
            ]
            ++ map (z: z.interface) zones
          )
        );
        trackScripts = [ "local_network" ];
        virtualIps = map (s: {
          addr = "${s.vip}/32";
          dev = s.interface;
        }) segments;
        extraConfig = ''
          version 3
          advert_int 0.2
          track_src_ip
          check_unicast_src
          unicast_fault_no_peer
          unicast_ttl 255
          notify_master "${role} master" root
          notify_backup "${role} backup" root
          notify_fault "${role} fault" root
          notify_stop "${role} stop" root
        '';
      };
    };
  };
}
