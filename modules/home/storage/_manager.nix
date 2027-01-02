{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.rclone-manager;
  home = config.home.homeDirectory;
  data = "${config.xdg.dataHome}/rclone-manager-nix";
  relativePath = lib.types.strMatching "[^./:][^/:]*(/[^./:][^/:]*)*";
  manual = {
    autoStart = false;
    cronEnabled = false;
    watchEnabled = false;
  };
  profiles =
    remote: opts:
    let
      prefix = "${remote}:";
      bisync =
        name: job:
        let
          path1 = prefix + job.remotePath;
          path2 = "${home}/${job.localPath}";
        in
        assert
          builtins.match "[A-Za-z0-9][A-Za-z0-9_.-]*" name != null
          || throw "Invalid RClone Manager bisync name";
        {
          name = "Nix - ${name}";
          value = {
            app = {
              autoStart = false;
              watchEnabled = job.watch;
              cronEnabled = job.schedule != null;
              cronExpression = job.schedule;
            };
            rclone = {
              inherit path1 path2;
              resilient = true;
              recover = true;
              # Keep the existing listings and path order. Never force a resync.
              workdir = "${config.xdg.stateHome}/rclone-bisync/work/${name}";
              compare = "size,modtime";
              createEmptySrcDirs = true;
              backupDir1 = "${path1}-backup/manager";
              backupDir2 = "${config.xdg.dataHome}/rclone-bisync-backup/${name}/manager";
            }
            // lib.optionalAttrs (job.maxDelete != null) { inherit (job) maxDelete; };
          };
        };
      inherit (opts) mount;
    in
    {
      bisyncConfigs = lib.mapAttrs' bisync opts.bisync;
      mountConfigs = lib.optionalAttrs mount.enable {
        "Nix - mount" = {
          app = manual // {
            inherit (mount) autoStart;
            vfsProfile = "Nix - mount";
          };
          rclone = {
            fs = prefix;
            mountPoint = "${home}/${mount.mountPoint}";
            mountType = "mount";
            mountOpt.AllowOther = mount.allowOther;
          };
        };
      };
      vfsConfigs = lib.optionalAttrs mount.enable {
        "Nix - mount" = {
          ReadOnly = mount.readOnly;
          DirCacheTime = "1m";
          PollInterval = "30s";
          CacheMode = mount.vfsCacheMode;
          CacheMaxSize = mount.vfsCacheMaxSize;
        };
      };
    };
  connections = pkgs.writeText "connections.json" (
    builtins.toJSON {
      _active = "Local";
      Local = {
        is_local = true;
        host = "127.0.0.1";
        port = 51900;
        config_path = cfg.configPath;
      };
    }
  );
  baseline = pkgs.runCommand "rclone-manager-profiles" { } ''
    mkdir -p "$out/default"
    ${lib.concatMapAttrsStringSep "\n" (
      name: opts:
      let
        profile = pkgs.writeText "profile.json" (builtins.toJSON (profiles name opts // { inherit name; }));
      in
      assert
        builtins.match "[A-Za-z0-9][A-Za-z0-9_.-]*" name != null
        || throw "Invalid RClone Manager remote name";
      ''cp ${profile} "$out/default/${name}.json"''
    ) cfg.remotes}
  '';
  launcher = pkgs.writeShellApplication {
    name = "rclone-manager";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.util-linux
      pkgs.rsync
      pkgs.gnugrep
    ];
    text = ''
      umask 077
      data=${lib.escapeShellArg data}
      [[ -r ${lib.escapeShellArg cfg.configPath} ]] || { echo "Waiting for rclone.conf" >&2; exit 1; }
      mkdir -p "$data"

      # Keep GUI edits across restarts, but not across boots or NixOS switches.
      # A second launch only raises the window. Never reset a running Manager.
      exec 9>"$data/.launcher.lock"
      system=""
      if [[ -L /run/current-system ]]; then
        system=$(stat -c %y /run/current-system)
      fi
      generation="$(cat /proc/sys/kernel/random/boot_id):$system:${baseline}:${connections}"
      if flock -n 9 && [[ ! -f "$data/.generation" || $(<"$data/.generation") != "$generation" ]]; then
        profiles="$data/remotes/profiles/default"
        for path in "$data" "$data/remotes" "$data/remotes/profiles" "$profiles" "$data/connections.json" "$profiles"/*.json; do
          if [[ -L "$path" ]] || { [[ -f "$path" ]] && grep -q '"__rcman_vault__"' "$path"; }; then
            echo "Refusing to reset linked or encrypted Manager settings: $path" >&2
            exit 1
          fi
        done
        install -m600 ${connections} "$data/connections.json"
        mkdir -p "$profiles"
        rsync -rp --checksum --chmod=D700,F600 --delete \
          --include='/*.json' --exclude='*' ${baseline}/default/ "$profiles/"
        printf '%s\n' "$generation" > "$data/.generation"
      fi
      ${lib.concatMapAttrsStringSep "\n" (
        _: opts:
        lib.optionalString opts.mount.enable "mkdir -p ${lib.escapeShellArg "${home}/${opts.mount.mountPoint}"}"
      ) cfg.remotes}

      export RCLONE_MANAGER_DATA_DIR="$data"
      export RCLONE_MANAGER_CORE_RCLONE_BINARY=${cfg.rclonePackage}/bin/rclone
      export RCLONE_MANAGER_CORE_COMPLETED_ONBOARDING=true
      export RCLONE_MANAGER_GENERAL_START_ON_STARTUP=false
      export RCLONE_MANAGER_RUNTIME_APP_AUTO_CHECK_UPDATES=false
      export RCLONE_MANAGER_RUNTIME_RCLONE_AUTO_CHECK_UPDATES=false
      ${lib.optionalString cfg.isolateKeyring ''
        # The proxy writes one readiness byte, then exits when the app closes fd 8.
        bus=$(mktemp -d "''${XDG_RUNTIME_DIR:?}/rcman.XXXXXXXX")
        exec 8< <(
          exec 9>&-
          trap 'rm -rf -- "$bus"' EXIT
          ${pkgs.xdg-dbus-proxy}/bin/xdg-dbus-proxy --fd=1 \
            "''${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}" "$bus/bus" --filter \
            --own=io.github.zarestia_dev.rclone-manager.SingleInstance \
            --own=com.rclone.manager.SingleInstance \
            --talk=org.kde.StatusNotifierWatcher \
            --talk=org.freedesktop.Notifications \
            --talk=org.freedesktop.portal.Desktop \
            --talk=org.freedesktop.FileManager1 \
            --talk=org.a11y.Bus
        )
        IFS= read -r -d "" -n 1 -t 10 <&8 || { echo "RClone Manager bus proxy failed" >&2; exit 1; }
        export DBUS_SESSION_BUS_ADDRESS="unix:path=$bus/bus"
      ''}
      exec ${cfg.package}/bin/rclone-manager "$@"
    '';
  };
in
{
  options.programs.rclone-manager = {
    enable = lib.mkEnableOption "RClone Manager";
    isolateKeyring = lib.mkEnableOption "a filtered desktop bus without Secret Service access";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../../../packages/rclone-manager { };
      defaultText = "The bundled RClone Manager package";
      description = "RClone Manager package providing bin/rclone-manager.";
    };
    rclonePackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.rclone;
      defaultText = lib.literalExpression "pkgs.rclone";
      description = "Rclone backend used by RClone Manager.";
    };
    configPath = lib.mkOption {
      type = lib.types.strMatching "/.+";
      default = "${config.xdg.configHome}/rclone/rclone.conf";
      defaultText = lib.literalExpression ''"''${config.xdg.configHome}/rclone/rclone.conf"'';
      description = "Absolute runtime path to an existing rclone.conf. Do not put credentials in the Nix store.";
    };
    autoStart = lib.mkEnableOption "starting RClone Manager in the graphical session's tray";
    remotes = lib.mkOption {
      description = ''
        Profiles for existing rclone remotes. GUI changes in the dedicated
        rclone-manager-nix profile directory survive app restarts, but are
        replaced on first launch after reboot, NixOS switch or profile change.
      '';
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.bisync = lib.mkOption {
            default = { };
            description = "Bisync pairs. Establish a baseline manually for new pairs.";
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  localPath = lib.mkOption {
                    type = relativePath;
                    description = "Directory relative to the user's home.";
                  };
                  remotePath = lib.mkOption {
                    type = relativePath;
                    description = "Directory relative to the remote root.";
                  };
                  watch = lib.mkEnableOption "watch the local folder for changes";
                  maxDelete = lib.mkOption {
                    type = lib.types.nullOr (lib.types.ints.between 0 100);
                    default = null;
                    description = "Maximum percentage of entries bisync may delete, or null for rclone's default.";
                  };
                  schedule = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                    description = "Five-field cron schedule, or null for no scheduled runs.";
                  };
                };
              }
            );
          };
          options.mount = {
            enable = lib.mkEnableOption "a Manager-owned mount";
            autoStart = lib.mkEnableOption "mounting when Manager starts";
            allowOther = lib.mkEnableOption "FUSE access for other users";
            readOnly = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether to prevent writes through the mount.";
            };
            mountPoint = lib.mkOption {
              type = lib.types.strMatching "mnt/[A-Za-z0-9][A-Za-z0-9._-]*";
              description = "Mount directory under mnt/ relative to the user's home.";
            };
            vfsCacheMode = lib.mkOption {
              type = lib.types.enum [
                "off"
                "minimal"
                "writes"
                "full"
              ];
              default = "off";
              description = "Rclone VFS disk cache mode.";
            };
            vfsCacheMaxSize = lib.mkOption {
              type = lib.types.str;
              default = "2G";
              description = "Maximum VFS cache size in rclone size units.";
            };
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ launcher ];
    xdg.desktopEntries.rclone-manager = {
      name = "RClone Manager";
      exec = "${launcher}/bin/rclone-manager";
      icon = "${cfg.package}/share/icons/hicolor/128x128/apps/rclone-manager.png";
      categories = [
        "Network"
        "FileTransfer"
      ];
    };
    systemd.user.services.rclone-manager = lib.mkIf cfg.autoStart {
      Unit = {
        Description = "RClone Manager desktop tray";
        After = [ "graphical-session.target" ];
        PartOf = [ "graphical-session.target" ];
        StartLimitIntervalSec = 60;
        StartLimitBurst = 3;
      };
      Service = {
        ExecStart = "${launcher}/bin/rclone-manager --tray";
        Restart = "on-failure";
        RestartSec = "10s";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };
}
