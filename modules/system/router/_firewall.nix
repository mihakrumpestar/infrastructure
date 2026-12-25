{
  config,
  lib,
  pkgs,
  ...
}:
let
  r = config.my.router;
  ha = r.mode == "ha";
  zones = builtins.attrValues r.zones;
  internet = builtins.filter (s: s.internet) zones;
  segments = zones ++ lib.optional (r.sync != null) r.sync;
  peer = if r.node == r.ha.primary then r.ha.standby else r.ha.primary;
  each = xs: f: lib.concatMapStringsSep "\n" f xs;
  list = xs: builtins.concatStringsSep ", " xs;
  inherit (r) paths;
  mark = p: toString p.table;
  forwards = map (
    f:
    f
    // {
      path = r.uplinks.${f.uplink};
      interface = r.zones.${f.zone}.interface;
      target =
        f.destination + lib.optionalString (f.port != f.destinationPort) ":${toString f.destinationPort}";
    }
  ) r.portForwards;
  reply =
    f:
    ''iifname "${f.interface}" ip saddr ${f.destination} ${f.protocol} sport ${toString f.destinationPort} ct direction reply ct status dnat ct mark ${mark f.path}'';
  # Never classify routed LAN, management, sync or upstream administration as Internet.
  local = list (map (s: s.subnet) (segments ++ paths));
  vips = zones ++ paths;
  interfaces = names: list (map (i: ''"${i}"'') names);
  devices = interfaces (lib.unique (map (s: s.interface) vips));
  wan = "{ ${interfaces r.wanInterfaces} }";
  managementPorts = list (
    map toString (
      lib.unique config.services.openssh.ports ++ lib.optional (r.dashboard != null) r.dashboard.port
    )
  );
  admin = lib.optionalString (r.administrators != [ ]) "ip saddr { ${list r.administrators} }";
  enableForwarding = pkgs.writeShellScript "router-forward" ''
    set -eu
    echo 1 > /proc/sys/net/ipv4/ip_forward
    echo 0 > /proc/sys/net/ipv4/conf/all/send_redirects
    echo 0 > /proc/sys/net/ipv4/conf/default/send_redirects
  '';
in
{
  networking.firewall.enable = lib.mkForce false;
  networking.nftables = {
    enable = true;
    flushRuleset = false;
    tables.router = {
      family = "inet";
      content = ''
        map preferred {
          type mark : mark
          flags timeout
          timeout ${toString r.selectorSeconds}s
        }
        ${lib.optionalString ha ''
          set owner {
            type ifname
            flags timeout
            timeout 5s
          }
        ''}
        set blocked {
          type ipv4_addr
          ${lib.optionalString (r.blockedAddresses != [ ]) "elements = { ${list r.blockedAddresses} }"}
        }
        ${each paths (p: ''
          counter ${p.name}_tx {}
          counter ${p.name}_rx {}
        '')}
        counter denied_input {}
        counter denied_forward {}
        ${lib.optionalString ha "counter conntrack_sync {}"}

        chain ingress {
          type filter hook prerouting priority mangle; policy accept;
          iifname ${wan} ip saddr { ${list (map (s: s.subnet) segments)} } drop
          ${each zones (z: ''
            iifname "${z.interface}" ip saddr != ${z.subnet} ip saddr != 0.0.0.0 drop
          '')}
          # Route server replies through the original uplink, not the current default.
          ${each forwards (f: ''
            ${reply f} meta mark set ct mark
          '')}
          # WAN replies use the main table to reach the client after reverse NAT.
          ip daddr { ${local}, 0.0.0.0/8, 127.0.0.0/8, 169.254.0.0/16, 224.0.0.0/3 } return
          ${each internet (z: ''
            iifname "${z.interface}" ip saddr ${z.subnet} ct direction original jump classify
          '')}
        }
        chain classify {
          meta mark set 0
          ct state new ct mark 0 ct mark set meta mark map @preferred
          ct mark != { ${list (map mark paths)} } counter name denied_forward drop
          meta mark set ct mark
        }
        ${lib.optionalString (forwards != [ ]) ''
          chain prerouting {
            type nat hook prerouting priority dstnat; policy accept;
            # Match both the physical ingress and VIP, even on a shared WAN.
            ${each forwards (f: ''
              iifname "${f.path.interface}" ip daddr ${f.path.vip} ${f.protocol} dport ${toString f.port} ct mark set ${mark f.path} counter dnat ip to ${f.target}
            '')}
          }
        ''}
        chain output {
          type filter hook output priority filter; policy accept;
          oifname "lo" accept
          ${each segments (s: ''
            ip daddr ${s.subnet} oifname != "${s.interface}" drop
          '')}
          # A transient networkd reconfiguration must not make a probe
          # succeed via the other path, even if a policy rule is absent.
          ${each paths (p: ''
            ip saddr ${p.source} ip daddr { ${list r.targets} } oifname != "${p.interface}" drop
            ip saddr ${p.source} ip daddr { ${list r.targets} } rt ip nexthop != ${p.gateway} drop
          '')}
        }
        chain input {
          type filter hook input priority filter; policy drop;
          iifname "lo" accept
          ct state invalid drop
          ip saddr @blocked drop
          ${lib.optionalString (ha && r.sync != null) ''
            iifname "${r.sync.interface}" ip saddr ${r.sync.addresses.${peer}} ip daddr ${r.sync.addresses.${r.node}} udp dport 3780 counter name conntrack_sync accept
            iifname "${r.sync.interface}" ip saddr ${r.sync.addresses.${peer}} ip daddr ${r.sync.addresses.${r.node}} tcp dport 8000 accept
          ''}
          ct state established,related accept
          ${each zones (z: ''
            ${lib.optionalString ha ''
              iifname "${z.interface}" ip saddr ${z.addresses.${peer}} ip daddr ${z.addresses.${r.node}} ip protocol 112 ip ttl 255 accept
            ''}
            ${lib.optionalString (z.dhcp != null) ''
              iifname "${z.interface}" udp sport 68 udp dport 67 accept
            ''}
            iifname "${z.interface}" ip saddr ${z.subnet} ip daddr { ${z.vip}, ${z.addresses.${r.node}} } meta l4proto { tcp, udp } th dport 53 accept
            iifname "${z.interface}" ip saddr ${z.subnet} ip daddr { ${z.vip}, ${z.addresses.${r.node}} } icmp type echo-request accept
            ${lib.optionalString z.management ''
              iifname "${z.interface}" ip saddr ${z.subnet} ${admin} ip daddr ${z.addresses.${r.node}} tcp dport { ${managementPorts} } accept
              ${lib.optionalString (r.dashboard != null && r.dashboard.activeDomain != null) ''
                iifname "${z.interface}" ip saddr ${z.subnet} ${admin} ip daddr ${z.vip} tcp dport ${toString r.dashboard.port} accept
              ''}
            ''}
          '')}
          counter name denied_input drop
        }
        chain forward {
          type filter hook forward priority filter; policy drop;
          ct state invalid drop
          ip saddr @blocked drop
          ip daddr @blocked drop
          ${lib.optionalString ha "iifname != @owner counter name denied_forward drop"}
          ${each forwards (f: ''
            iifname "${f.path.interface}" oifname "${f.interface}" ip daddr ${f.destination} ${f.protocol} dport ${toString f.destinationPort} ct direction original ct status dnat ct mark ${mark f.path} counter name ${f.uplink}_rx accept
            ${reply f} oifname "${f.path.interface}" ct state established jump outbound
          '')}
          ${each r.permits (
            p:
            let
              a = r.zones.${p.from};
              b = r.zones.${p.to};
            in
            ''
              iifname "${a.interface}" oifname "${b.interface}" ip saddr ${a.subnet} ip daddr ${p.destination} ${p.protocol} dport ${toString p.port} accept
              iifname "${b.interface}" oifname "${a.interface}" ip saddr ${p.destination} ip daddr ${a.subnet} ${p.protocol} sport ${toString p.port} ct state established accept
            ''
          )}
          ${each internet (z: ''
            iifname "${z.interface}" oifname ${wan} ip saddr ${z.subnet} ct direction original jump outbound
            iifname ${wan} oifname "${z.interface}" ip daddr ${z.subnet} ct state established,related jump inbound
          '')}
          counter name denied_forward drop
        }
        chain outbound {
          ${each paths (p: ''
            oifname "${p.interface}" ct mark ${mark p} meta mark ${mark p} rt ip nexthop ${p.gateway} counter name ${p.name}_tx accept
          '')}
        }
        chain inbound {
          ${each paths (p: ''
            iifname "${p.interface}" ct mark ${mark p} counter name ${p.name}_rx accept
          '')}
        }
        ${lib.optionalString (r.inspection != "off") ''
          chain inspect {
            type filter hook forward priority 10; policy accept;
            queue num 0 bypass
          }
        ''}
        chain postrouting {
          type nat hook postrouting priority srcnat; policy accept;
          ${each paths (p: ''
            oifname "${p.interface}" ct mark ${mark p} snat ip to ${p.vip}
          '')}
        }
      '';
    };
  };
  # Do not let a failed start configure the network, or a stop remove the
  # default-deny input policy. The native reload replaces the table atomically.
  systemd.services.systemd-networkd = {
    requires = [ "nftables.service" ];
    after = [ "nftables.service" ];
  };
  systemd.services.nftables.serviceConfig = {
    ExecStartPost = lib.mkAfter [ enableForwarding ];
    ExecStop = lib.mkForce (
      pkgs.writeShellScript "router-stop-forwarding" ''
        echo 0 > /proc/sys/net/ipv4/ip_forward
      ''
    );
  };

  # Keep the forwarding permit separate from observability. Notifications run
  # after VIP installation, so even a new master must wait for state import.
  # The TTL closes the gate if the checker hangs; the timer also heals reloads.
  systemd.services.router-owner = lib.mkIf ha {
    description = "Admit forwarding only on the synchronized VIP owner";
    # The periodic run plus a VRRP notification can exceed the default
    # five starts per ten seconds. Do not lose the path watcher on promotion.
    startLimitIntervalSec = 0;
    after = [ "nftables.service" ];
    path = [
      pkgs.iproute2
      pkgs.nftables
      pkgs.systemd
    ];
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "2s";
      CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
    };
    script = ''
      owns_all() {
        test -f /run/router-ha/ready || return 1
        systemctl is-active --quiet keepalived.service || return 1
        ${each vips (s: ''
          test -n "$(ip -4 -o addr show dev ${s.interface} to ${s.vip}/32)" || return 1
        '')}
      }
      {
        echo 'flush set inet router owner'
        if owns_all; then
          echo 'add element inet router owner { ${devices} }'
        fi
      } | nft -f -
    '';
  };
  systemd.paths.router-owner = lib.mkIf ha {
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathChanged = "/run/router-ha/ready";
  };
  systemd.timers.router-owner = lib.mkIf ha {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1s";
      OnUnitInactiveSec = "2s";
      AccuracySec = "100ms";
    };
  };
}
