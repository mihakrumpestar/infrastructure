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
  interfaces = lib.unique (map (p: p.interface) shaped) ++ r.lanInterfaces;
  devices = map (i: "sys-subsystem-net-devices-${utils.escapeSystemdPath i}.device") interfaces;
  framing = p: "overhead ${toString p.sqm.overhead} mpu ${toString p.sqm.mpu}";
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
          oifname "${p.interface}" ip saddr ${p.source} meta priority set 1:${p.band}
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
      # Uploads share the path's WAN band. Downloads are limited per
      # physical LAN egress after reverse NAT, including its VLANs.
      script = ''
        for dev in ${toString interfaces}; do
          tc qdisc replace dev "$dev" root handle 1: prio bands ${toString (count + 1)} priomap ${priomap}
          tc qdisc replace dev "$dev" parent 1:${bypass} handle ${bypass}0: fq_codel
        done
        ${each (p: ''
          tc qdisc replace dev ${p.interface} parent 1:${p.band} handle ${p.band}0: cake \
            bandwidth ${toString p.sqm.uploadKbit}kbit besteffort split-gso ${framing p} nat dual-srchost
          for dev in ${toString r.lanInterfaces}; do
            tc qdisc replace dev "$dev" parent 1:${p.band} handle ${p.band}0: cake \
              bandwidth ${toString p.sqm.downloadKbit}kbit besteffort split-gso ${framing p} ingress dual-dsthost
          done
        '') shaped}
      '';
      postStop = ''
        for dev in ${toString interfaces}; do
          tc qdisc del dev "$dev" root handle 1: 2>/dev/null || true
        done
      '';
    };
  };
}
