{ den, ... }:
{
  den.aspects.vm-guest = {
    includes = [ den.aspects.admin ];
    nixos =
      { modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

        services.qemuGuest.enable = true;

        # Keep both the virtual display and serial console available.
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,115200n8"
        ];

        # users.users.root.openssh.authorizedKeys.keys set in host, as they may be in homelab or as a VPS

        # VM guests use SSH host keys as age identity (TPM is not available)
        my.secrets.useTpm = false;
      };
  };
}
