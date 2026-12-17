{ inputs, ... }:
let
  extraStorage = "${inputs.infrastructure-secrets}/modules/home/storage.nix";
in
{
  home.storage-mount = {
    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        mount =
          {
            localConfig ? null,
            autoMount ? false,
            allowOther ? false,
          }:
          let
            useSharedConfig = localConfig == null;
            configPath = if useSharedConfig then config.sops.secrets.rclone_conf.path else localConfig;
          in
          {
            Unit = {
              Description = "rclone: Remote FUSE filesystem for cloud storage config %i";
              Documentation = "man:rclone(1)";
              After = [ "network-online.target" ] ++ lib.optional useSharedConfig "sops-nix.service";
              Wants = [ "network-online.target" ];
              StartLimitIntervalSec = "120s";
              StartLimitBurst = 3;
            }
            // lib.optionalAttrs (!useSharedConfig) {
              ConditionFileNotEmpty = localConfig;
            };
            Install.WantedBy = lib.optional autoMount "default.target";
            Service = {
              Type = "notify";
              ExecStartPre = [
                "-${pkgs.coreutils}/bin/mkdir -p %h/mnt/%i"
                # Force unmount any leftover mount
                "${pkgs.bash}/bin/bash -c \"if ${pkgs.util-linux}/bin/findmnt -rno TARGET %h/mnt/%i; then /run/wrappers/bin/fusermount3 -uz %h/mnt/%i; fi\""
              ];
              ExecStart = ''
                ${pkgs.rclone}/bin/rclone mount \
                  --config=${configPath} \
                  --dir-cache-time 1m0s \
                  --poll-interval 30s \
                  --vfs-cache-mode full \
                  --vfs-cache-max-size 2G \
                  --vfs-cache-poll-interval 30s \
                  --log-level INFO \
                  ${if allowOther then "--umask 022 --allow-other" else "--umask 077"} \
                  %i: %h/mnt/%i
              ''; # No --log-file: output reaches the (size-capped) journal via
              # stderr; /tmp would leak the browsed file inventory world-readably.
              # Debug with "-vv \"
              ExecStop = "/run/wrappers/bin/fusermount3 -u %h/mnt/%i";
              # NixOS patch
              Environment = [ "PATH=/run/wrappers/bin/:$PATH" ];
              # Restart settings
              Restart = "on-failure";
              RestartSec = "10s";
            }
            // lib.optionalAttrs (!allowOther) {
              UMask = "0077";
            };
          };

      in
      {
        imports = lib.optional (builtins.pathExists extraStorage) (import extraStorage { inherit mount; });
        config.systemd.user.services = {
          "rclone@" = mount { allowOther = true; };
          "rclone@nextcloud-personal" = mount {
            autoMount = true;
            allowOther = true;
          };
        };
      };
  };
}
