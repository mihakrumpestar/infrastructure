{ config, pkgs, ... }:
let
  r = config.my.router;
  controller = pkgs.writeShellScript "router-wan" (builtins.readFile ./wan.sh);
  capabilities = [
    "CAP_NET_ADMIN"
    "CAP_NET_RAW"
  ];
in
{
  systemd.services.router-wan = {
    description = "Monitor WAN paths and select the default for new flows";
    wantedBy = [ "multi-user.target" ];
    wants = [ "nftables.service" ];
    after = [
      "nftables.service"
      "systemd-networkd.service"
    ];
    startLimitIntervalSec = 0;
    path = [
      pkgs.coreutils
      pkgs.iproute2
      pkgs.iputils
      pkgs.dig
      pkgs.jq
      pkgs.nftables
      pkgs.systemd
    ];
    environment = {
      LC_ALL = "C";
      WAN = r.wan;
      TARGETS = builtins.concatStringsSep " " r.targets;
      DNS_PROBES = if r.dnsProbes then "yes" else "no";
      FAILURE_ROUNDS = toString r.failureRounds;
      RECOVERY_SECONDS = toString r.recoverySeconds;
      UPLINKS = builtins.toJSON (
        map (p: {
          inherit (p)
            name
            table
            source
            gateway
            ;
        }) r.paths
      );
    };
    serviceConfig = {
      Type = "exec";
      ExecStart = toString controller;
      ExecStopPost = "${controller} --withdraw";
      Restart = "always";
      RestartSec = "1s";
      WatchdogSec = "5s";
      NotifyAccess = "all";
      WatchdogSignal = "SIGKILL";
      TimeoutStopSec = "4s";
      DynamicUser = true;
      RuntimeDirectory = "router-wan";
      RuntimeDirectoryMode = "0755";
      RuntimeDirectoryPreserve = "restart";
      UMask = "0022";
      AmbientCapabilities = capabilities;
      CapabilityBoundingSet = capabilities;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_NETLINK"
        "AF_UNIX"
      ];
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
}
