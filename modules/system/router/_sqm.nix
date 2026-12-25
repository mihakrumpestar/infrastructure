{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  r = config.my.router;
  shaped = lib.imap1 (i: p: p // { band = lib.toHexString i; }) (
    builtins.filter (p: p.sqm != null) r.paths
  );
  count = builtins.length shaped;
  bypass = lib.toHexString (count + 1);
  # tc class identifiers use hex, but priomap uses zero-based decimal indices.
  priomap = builtins.concatStringsSep " " (builtins.genList (_: toString count) 16);
  each = lib.concatMapStringsSep "\n";
  devices = map (i: "sys-subsystem-net-devices-${utils.escapeSystemdPath i}.device") [
    r.wan
    r.lan
  ];
in
{
  config = lib.mkIf (shaped != [ ]) {
    assertions = [
      {
        assertion = count <= 15;
        message = "router: prio supports 16 bands; reserve one for unshaped traffic.";
      }
    ];
    # Classify after routing and inspection without changing routing marks.
    # Router-originated traffic uses the path's source rather than a flow mark.
    networking.nftables.tables.router.content = lib.mkAfter ''
      chain uplink_sqm {
        type filter hook postrouting priority filter; policy accept;
        ${each (p: ''
          ct mark ${toString p.table} meta priority set 1:${p.band}
          oifname "${r.wan}" ip saddr ${p.source} meta priority set 1:${p.band}
        '') shaped}
      }
    '';
    boot.kernelModules = [
      "sch_cake"
      "sch_prio"
      "sch_fq_codel"
    ];
    systemd.services.router-sqm = {
      description = "Shape configured uplinks independently without limiting local routing";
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
      # Each shaped path gets a CAKE band on both trunks. Ordinary TOS and
      # unshaped paths go to the last band, after reverse NAT on the LAN.
      script = ''
        for dev in ${r.wan} ${r.lan}; do
          tc qdisc replace dev "$dev" root handle 1: prio bands ${toString (count + 1)} priomap ${priomap}
          tc qdisc replace dev "$dev" parent 1:${bypass} handle ${bypass}0: fq_codel
        done
        ${each (p: ''
          tc qdisc replace dev ${r.wan} parent 1:${p.band} handle ${p.band}0: cake \
            bandwidth ${toString p.sqm.uploadKbit}kbit besteffort split-gso overhead 44 mpu 84 nat dual-srchost
          tc qdisc replace dev ${r.lan} parent 1:${p.band} handle ${p.band}0: cake \
            bandwidth ${toString p.sqm.downloadKbit}kbit besteffort split-gso overhead 44 mpu 84 ingress dual-dsthost
        '') shaped}
      '';
      postStop = ''
        for dev in ${r.wan} ${r.lan}; do
          tc qdisc del dev "$dev" root handle 1: 2>/dev/null || true
        done
      '';
    };
  };
}
