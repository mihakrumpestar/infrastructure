{
  config,
  lib,
  pkgs,
  ...
}:
let
  r = config.my.router;
  enabled = r.inspection != "off";
  blocking = r.inspection == "block";
  approved = if blocking then r.inspectSids else [ ];
  # The first rollout uses the protocol anomaly signatures shipped with
  # this exact engine. Blocking always requires an explicit reviewed file.
  baseline = pkgs.runCommand "router-protocol-events.rules" { } ''
    cd ${pkgs.suricata}/share/suricata/rules
    cat {dns,http,http2,tls,ssh,app-layer}-events.rules > "$out"
  '';
  home = lib.concatMapStringsSep "," (zone: zone.subnet) (builtins.attrValues r.zones);
  settings = pkgs.writeText "router-suricata.yaml" ''
    %YAML 1.1
    ---
    vars:
      address-groups:
        HOME_NET: "[${home}]"
        EXTERNAL_NET: "!$HOME_NET"
    classification-file: ${pkgs.suricata}/etc/suricata/classification.config
    reference-config-file: ${pkgs.suricata}/etc/suricata/reference.config
    threshold-file: ${pkgs.writeText "router-threshold.config" ""}
    default-log-dir: /var/log/suricata
    unix-command:
      enabled: no
    nfq:
      mode: accept
      fail-open: yes
    # NFQUEUE selects IPS defaults even with alert-only rules. Never turn
    # resource limits, parser errors or invalid streams into block policies.
    exception-policy: ignore
    stream:
      midstream: yes
      inline: ${if blocking then "yes" else "no"}
      drop-invalid: no
      reassembly:
        urgent:
          policy: inline
    outputs:
      - eve-log:
          enabled: yes
          filetype: regular
          filename: eve.json
          types:
            - alert:
                verdict: yes
                metadata: no
            - drop:
                alerts: yes
                verdict: yes
            - stats
  '';
  engine = "${pkgs.suricata}/bin/suricata -q 0 -c ${settings} --init-errors-fatal";
  # -T exercises the pinned binary's NFQ option and loads the exact rules
  # before activation, without binding a queue. -S excludes any other files.
  rules =
    pkgs.runCommand "router-suricata.rules"
      {
        LC_ALL = "C.UTF-8";
        rulesFile = if r.rulesFile == null then baseline else r.rulesFile;
      }
      ''
        ${pkgs.gawk}/bin/gawk -v approved="${toString approved}" -f ${./inspection.awk} "$rulesFile" > "$out"
        ${engine} -T -l "$TMPDIR" -S "$out"
      '';
in
{
  assertions = [
    {
      assertion =
        if r.rulesFile == null then
          !blocking
        else
          builtins.isPath r.rulesFile || lib.isStorePath r.rulesFile;
      message = "Blocking requires an explicit, immutable, reviewed rulesFile (Nix path or store file).";
    }
    {
      assertion = blocking == (r.inspectSids != [ ]);
      message = "Supply nonempty inspectSids only in router inspection block mode.";
    }
    {
      assertion = !config.services.suricata.enable;
      message = "The router owns suricata.service; do not enable interface capture or automatic rule updates.";
    }
  ];

  boot.kernelModules = lib.mkIf enabled [ "nfnetlink_queue" ];

  # The stock service requires interface capture and enables an updater.
  systemd.services.suricata = lib.mkIf enabled {
    description = "Inspect permitted router traffic on NFQUEUE 0 (${r.inspection})";
    wantedBy = [ "multi-user.target" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      Type = "exec";
      ExecStart = "${engine} -S ${rules}";
      Restart = "on-failure";
      RestartSec = "5s";
      DynamicUser = true;
      LogsDirectory = "suricata";
      LogsDirectoryMode = "0750";
      UMask = "0027";
      AmbientCapabilities = [ "CAP_NET_ADMIN" ];
      CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
      NoNewPrivileges = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictNamespaces = true;
      LockPersonality = true;
    };
  };

  # NFQUEUE bypass only helps when there is no listener. A hung listener
  # can still hold packets. Observe queue 0 locally, never restart an idle
  # engine and never undo a deliberate administrative stop.
  systemd.services.router-inspection-guard = lib.mkIf enabled {
    description = "Recover a stalled inline inspection queue";
    wantedBy = [ "multi-user.target" ];
    after = [ "suricata.service" ];
    path = [
      pkgs.coreutils
      pkgs.systemd
    ];
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "2s";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateDevices = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
    };
    script = ''
      set -eu
      queue=/proc/net/netfilter/nfnetlink_queue
      last=""
      progress=0
      stuck=0
      while sleep 1; do
        sample=""
        if [[ -r $queue ]]; then
          while read -r number listener pending mode range dropped lost sequence rest; do
            [[ $number == 0 && $pending != 0 ]] || continue
            # NFQUEUE assigns an ID *before* netlink delivery. With
            # fail-open the queue's lost field can stay zero on overflow.
            # Subtract socket drops for the matching NETLINK_NETFILTER
            # (12) port ID, not the process PID, as well as pending work.
            while read -r sk protocol port groups rmem wmem dump locks drops inode; do
              [[ $protocol == 12 && $port == "$listener" ]] || continue
              pid=$(systemctl show -p MainPID --value suricata.service)
              [[ $pid != 0 ]] || break
              sample="$pid:$listener:$inode"
              completed=$(((sequence - pending - drops) & 0xffffffff))
              delta=$(((completed - progress) & 0xffffffff))
              break
            done < /proc/net/netlink
            break
          done < "$queue"
        fi
        # The two /proc snapshots are not atomic. Ignore backward jitter
        # from drops during sampling, allowing for 32-bit counter rollover.
        if [[ -z $sample ]]; then
          stuck=0
        elif [[ $sample != "$last" ]] || (( delta > 0 && delta < 0x80000000 )); then
          progress=$completed
          stuck=0
        else
          stuck=$((stuck + 1))
        fi
        last=$sample
        if (( stuck >= 5 )); then
          if [[ $(systemctl show -p MainPID --value suricata.service) == "$pid" ]] &&
              systemctl is-active --quiet suricata.service; then
            echo "NFQUEUE 0 stalled; terminating Suricata PID $pid for supervised restart" >&2
            systemctl kill --kill-whom=main --signal=KILL suricata.service || true
          fi
          stuck=0
        fi
      done
    '';
  };

  services.logrotate.settings."/var/log/suricata/eve.json" = lib.mkIf enabled {
    frequency = "daily";
    maxsize = "100M";
    rotate = 7;
    compress = true;
    delaycompress = true;
    create = false;
    postrotate = ''
      ${pkgs.systemd}/bin/systemctl kill --signal=HUP --kill-whom=main suricata.service || true
    '';
  };
}
