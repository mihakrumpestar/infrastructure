let
  # Disabling S3 also skips the upload hook, regardless of enableS3CacheUpload.
  enableS3Cache = true;
  enableS3CacheUpload = true;
  keyPath = "/tmp/disko-encryption-password.txt";

  # Keep the build host's other caches, including any per-run overrides.
  buildWithoutS3Cache = [
    "sh"
    "-c"
    ''
      set -ef
      configured=$(nix config show substituters)
      keep=
      for url in $configured; do
        case "$url" in
          s3://*) continue ;;
        esac
        keep="''${keep:+$keep }$url"
      done
      exec nix build --option substituters "$keep" "$@"
    ''
    "panix-build"
  ];

  # The host running Panix builds every target. Only cache builders have
  # the hook, and Panix's restricted config evaluator cannot inspect /etc.
  buildWithS3CacheUpload = [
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

  withCacheSettings =
    _: machine:
    machine
    // {
      nix.buildCommand =
        if !enableS3Cache then
          buildWithoutS3Cache
        else if enableS3CacheUpload then
          buildWithS3CacheUpload
        else
          null;
    };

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
    # Read the initialized worktree even when only the private checkout changed.
    url = "git+file://${toString ./.}?submodules=1";
    nixosConfigurations = builtins.mapAttrs withCacheSettings {
      # For these three machines, enroll FIDO2 interactively after reboot:
      # systemd-cryptenroll --fido2-device=auto --fido2-with-client-pin=no --fido2-with-user-presence=yes --wipe-slot=all /dev/nvme0n1p2
      personal-workstation = encryptedMachine [ ];
      personal-laptop = encryptedMachine [ ];
      mihakrumpestar-work-laptop = encryptedMachine [ ];

      vm-01 = { };
      router-01.autoRollback = true;

      kiosk = encryptedMachine [ (enrollTpm "/dev/nvme0n1p2") ];
    };
  };
}
