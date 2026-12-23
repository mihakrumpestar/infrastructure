{
  den,
  inputs,
  secrets,
  ...
}:
let
  data = (import "${secrets}/secrets/data.nix").root;
  # Pin only each selected RPZ file in the router closure.
  hagezi = name: builtins.path { path = "${inputs.dns-hagezi}/rpz/${name}.txt"; };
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
        inherit (data.router-01)
          macAddresses
          uplinks
          zones
          dnsOverrides
          blockedDomains
          allowedDomains
          ;
        urlhausFile = builtins.path { path = "${inputs.dns-adguard}/assets/filter_11.txt"; };
        dnsPolicyZones = {
          pro = hagezi "pro";
          # Full TIF is published as two complementary zones.
          tif-1 = hagezi "tif-1";
          tif-2 = hagezi "tif-2";

          # Independent content policies, not part of ad or threat filtering.
          gambling = hagezi "gambling";
          nsfw = hagezi "nsfw";
        };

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
