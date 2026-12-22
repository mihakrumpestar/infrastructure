{ den, inputs, ... }:
let
  data = (import "${inputs.infrastructure-secrets}/secrets/data.nix").root;
in
{
  den.aspects.router-01 = {
    includes = [
      den.aspects.vm-guest
      den.aspects.router
    ];
    nixos = {
      users.users.root.openssh.authorizedKeys.keys = [ data.ssh_authorized_keys.vms ];

      my.disks = {
        platform = "guest";
        bootDisk = "/dev/vda";
      };
      my.impermanence.enable = false;
      disko.devices.disk.system.imageSize = "32G";
      disko.imageBuilder = {
        imageFormat = "qcow2";
        useVirtualDevices = false;
      };

      my.router = {
        mode = "standalone";
        inherit (data.router-01) macAddresses uplinks zones;

        dnsProbes = true;
        fiberSqm = {
          downloadKbit = 332500;
          uploadKbit = 95000;
        };

        administrators = [ ]; # All addresses on the management LAN.
        inspection = "alert";
      };
    };
  };
}
