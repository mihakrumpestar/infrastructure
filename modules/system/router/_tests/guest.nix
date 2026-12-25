r:
let
  macAddresses = {
    wan = "02:00:00:00:01:01";
    lan = "02:00:00:00:01:02";
  };
  nic = vlan: mac: [
    "-device virtio-net-pci,netdev=port${vlan},mac=${mac}"
    ''-netdev vde,id=port${vlan},sock="$QEMU_VDE_SOCKET_${vlan}"''
  ];
in
{
  imports = [ ../_module.nix ];
  # Replay the evaluated Den options, letting the module derive read-only
  # probe sources again. Only the isolated VDE switches see these NICs.
  my.router = removeAttrs r [ "paths" ] // {
    uplinks = builtins.mapAttrs (_: u: removeAttrs u [ "source" ]) r.uplinks;
    inherit macAddresses;
  };
  # Put LAN first so only the production .link files can name the NICs.
  virtualisation.qemu.options = nic "2" macAddresses.lan ++ nic "1" macAddresses.wan;
}
