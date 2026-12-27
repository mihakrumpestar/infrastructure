{ den, ... }:
{
  den.aspects.kiosk-01 = {
    includes = [
      den.aspects.client
      den.aspects.kiosk
    ];
    nixos =
      { pkgs, ... }:
      {
        # Surface Pro 4, Core m3-6Y30, 4 GiB RAM, 128 GB Samsung NVMe.
        imports = [ ./_hardware-configuration.nix ];

        my = {
          disks = {
            platform = "physical";
            bootLoader = "systemd-boot";
            bootDisk = "/dev/nvme0n1";
            swapSize = "4G";
          };

          # Only the legacy SHA-1 PCR bank is available. The persistent
          # Ed25519 host key is also the SOPS identity, as on router-01.
          secrets.useTpm = false;
          impermanence.fullyImpermanent = true;
          networking.homeWifi.enable = true;
        };

        # NetworkManager uses DHCP. The reservation follows the USB Ethernet adapter.
        services.logind.settings.Login.HandleLidSwitch = "ignore";
        hardware.graphics.extraPackages = [ pkgs.intel-media-driver ];

        # Avoid self-refresh artifacts when the Samsung panel is the fallback.
        boot.kernelParams = [ "i915.enable_psr=0" ];
      };
  };
}
