{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  r = config.my.router;
  sqm = r.fiberSqm;
  devices = map (i: "sys-subsystem-net-devices-${utils.escapeSystemdPath i}.device") [
    r.wan
    r.lan
  ];
in
{
  config = lib.mkIf (sqm != null) {
    boot.kernelModules = [
      "sch_cake"
      "sch_prio"
      "sch_fq_codel"
    ];
    systemd.services.router-sqm = {
      description = "Shape fiber Internet traffic without limiting LTE or local routing";
      wantedBy = [ "multi-user.target" ] ++ devices;
      bindsTo = devices;
      after = [ "systemd-networkd.service" ] ++ devices;
      path = [ pkgs.iproute2 ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = "10s";
        CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
      };
      # Only explicit class 1:1 enters the shaper. All ordinary TOS values
      # default to 1:2. Use one aggregate downlink across the entire LAN
      # trunk, after reverse NAT has exposed each client's address.
      script = ''
        configure() {
          dev=$1
          rate=$2
          shift 2
          tc qdisc replace dev "$dev" root handle 1: prio bands 2 \
            priomap 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1
          tc qdisc replace dev "$dev" parent 1:2 handle 20: fq_codel
          tc qdisc replace dev "$dev" parent 1:1 handle 10: cake bandwidth "''${rate}kbit" \
            besteffort split-gso overhead 44 mpu 84 "$@"
        }
        configure ${r.wan} ${toString sqm.uploadKbit} nat dual-srchost
        configure ${r.lan} ${toString sqm.downloadKbit} ingress dual-dsthost
      '';
      postStop = ''
        for dev in ${r.wan} ${r.lan}; do
          tc qdisc del dev "$dev" root handle 1: 2>/dev/null || true
        done
      '';
    };
  };
}
