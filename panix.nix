let
  keyPath = "/tmp/disko-encryption-password.txt";

  encryptedMachine = hooks: {
    bootstrap = {
      diskEncryptionKeys = [
        {
          localPath = keyPath;
          remotePath = keyPath;
        }
      ];
      postBootstrapHooks = hooks;
    };
  };

  enrollTpm =
    device:
    ''systemd-cryptenroll --unlock-key-file=${keyPath} --tpm2-device=auto --tpm2-with-pin=no --tpm2-pcrs="" --wipe-slot=all ${device}'';
in
{
  flags = {
    timeout = "5500s";
    localMachineHostname = "tmp";
  };

  fleet.infrastructure = {
    url = ".";
    nixosConfigurations = {
      # For these three machines, enroll FIDO2 interactively after reboot:
      # systemd-cryptenroll --fido2-device=auto --fido2-with-client-pin=no --fido2-with-user-presence=yes --wipe-slot=all /dev/nvme0n1p2
      personal-workstation = encryptedMachine [ ];
      personal-laptop = encryptedMachine [ ];
      mihakrumpestar-work-laptop = encryptedMachine [ ];

      vm-01 = { };

      kiosk = encryptedMachine [ (enrollTpm "/dev/nvme0n1p2") ];
    };
  };
}
