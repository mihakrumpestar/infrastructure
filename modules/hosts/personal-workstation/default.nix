{ den, home, ... }:
{
  den.aspects.personal-workstation = {
    includes = [
      den.aspects.client
      den.aspects.docker
      den.aspects.podman
      den.aspects.virtualization

      home.backup
      home.dead-mens-switch
    ];
    nixos =
      { pkgs, ... }:
      {
        /*
          Hardware:
            MoreFine S500+
            AMD Ryzen 9 5900HX
            32 GB RAM
            512 GB NVMe SSD
        */

        imports = [ ./_hardware-configuration.nix ];

        my = {
          disks = {
            platform = "physical";
            bootDisk = "/dev/nvme0n1";
            swapSize = "32G";
            encryptRoot = "fido2";
          };

          networking.homeWifi.enable = true;

          nixCache.builder = true;
        };

        home-manager.users."krumpy-miha" = {
          my.home.fullAutostart.enable = true;

          # The system prune job cannot see this user's rootless image store.
          systemd.user.services.podman-image-prune = {
            Unit.Description = "Remove unused rootless Podman images created over 30 days ago";
            Service = {
              Type = "oneshot";
              ExecStart = "${pkgs.podman}/bin/podman --remote=false image prune --all --force --filter until=720h";
            };
          };
          systemd.user.timers.podman-image-prune = {
            Unit.Description = "Weekly rootless Podman image cleanup";
            Timer = {
              OnCalendar = "weekly";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };

        # git clone https://github.com/FAForever/faf-linux
        # cd faf-linux
        # steam-run bash
        # ./setup.sh
        # ./run
        # ./run-offline
        programs.steam = {
          enable = true;
          package =
            with pkgs;
            steam.override {
              # deadnix: skip
              extraPkgs = pkgs: [
                jq
                cabextract
                wget
                pkgsi686Linux.libpulseaudio
                pkgsi686Linux.freetype
                pkgsi686Linux.libxcursor
                pkgsi686Linux.libxcomposite
                pkgsi686Linux.libxi
                pkgsi686Linux.libxrandr
              ];
            };
        };
      };
  };
}
