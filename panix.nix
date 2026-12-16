let
  keyPath = "/tmp/disko-encryption-password.txt";

  # The host running Panix builds every target. Only cache builders have
  # the hook, and Panix's restricted config evaluator cannot inspect /etc.
  buildCommand = [
    "sh"
    "-c"
    ''
      if [ -x /etc/nix-cache-upload ]; then
        set -- --option post-build-hook /etc/nix-cache-upload "$@"
      fi
      exec nix build "$@"
    ''
    "panix-build"
  ];

  withCacheUpload = _: machine: machine // { nix.buildCommand = buildCommand; };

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
    nixosConfigurations = builtins.mapAttrs withCacheUpload {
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
