{ secrets, sopsFile, ... }:
let
  data = import "${secrets}/secrets/data.nix";
  router = data.root.router-01;
in
{
  den.aspects.kiosk.nixos =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.networking) hostName;
      inherit (data.${hostName}) dashboard;
      user = "kiosk";
      cageUnit = [ config.systemd.services.cage-tty1.name ];

      # Only send the device key to an HTTPS Home Assistant host with a LAN override.
      endpoint = builtins.match "https://(home-assistant\\.([a-z0-9.-]+))(:443)?(/.*)?" dashboard;
      host =
        if endpoint == null then
          throw "Invalid kiosk dashboard: expected https://home-assistant.<domain>/<path>"
        else
          builtins.head endpoint;

      session = import ./_kiosk-session.nix {
        inherit pkgs dashboard host;
        gateway = router.dnsOverrides.${builtins.elemAt endpoint 1};
        policy = config.sops.templates."kiosk.json".path;
      };

      brightness = pkgs.buildGoModule {
        name = "kiosk-brightness";
        src = ../../../scripts/kiosk-brightness;
        vendorHash = null;
      };
    in
    {
      users.groups.${user} = { };
      users.users.${user} = {
        isNormalUser = true;
        group = user;
        hashedPassword = "!";
        shell = "${pkgs.shadow}/bin/nologin";
      };

      services.cage = {
        enable = true;
        inherit user;
        program = lib.getExe session;
        restartIfChanged = true;
        extraArguments = [ "-s" ];
        environment.WLR_LIBINPUT_NO_DEVICES = "1";
      };

      # Don't let autovt@tty1 evict Cage when switching virtual terminals.
      systemd.targets.getty.wants = lib.mkForce [ ];
      systemd.services.cage-tty1 = {
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "sops-install-secrets.service"
        ];
        requires = [ "sops-install-secrets.service" ];
        serviceConfig = {
          Restart = "always";
          RestartSec = "3s";
          RuntimeDirectory = "kiosk-chromium";
          RuntimeDirectoryMode = "0700";
        };
      };

      # Node-RED posts to the display over the home LAN, not the public gateway.
      networking.firewall.extraInputRules = ''
        ip saddr ${router.zones.home.subnet} tcp dport 8080 accept
      '';
      hardware.i2c.enable = true;
      services.udev.packages = [ pkgs.brightnessctl ];
      sops.secrets.brightness_env = {
        sopsFile = sopsFile "home-network";
        key = "kiosk/brightness_env";
        restartUnits = [ config.systemd.services.kiosk-brightness.name ];
      };
      systemd.services.kiosk-brightness = {
        description = "Kiosk display power and brightness";
        wantedBy = cageUnit;
        partOf = cageUnit;
        after = cageUnit;
        path = [
          pkgs.kanshi
          pkgs.brightnessctl
          pkgs.ddcutil
        ];
        # Only this service gets the brightness token and supplementary groups.
        script = ''
          export XDG_RUNTIME_DIR="/run/user/$UID" WAYLAND_DISPLAY=wayland-0
          exec ${brightness}/bin/kiosk-brightness
        '';
        serviceConfig = {
          User = user;
          SupplementaryGroups = [
            "video"
            config.hardware.i2c.group
          ];
          EnvironmentFile = config.sops.secrets.brightness_env.path;
          NoNewPrivileges = true;
          Restart = "on-failure";
          RestartSec = "3s";
        };
      };

      programs.chromium = {
        enable = true;
        extraOpts = {
          BrowserSignin = 0;
          PasswordManagerEnabled = false;
          TranslateEnabled = false;
          DnsOverHttpsMode = "off";
          DeveloperToolsAvailability = 2;
        };
      };

      # SOPS injects the key at runtime. The leading dot excludes subdomains.
      sops.secrets.home_assistant_key.sopsFile = sopsFile hostName;
      sops.templates."kiosk.json" = {
        path = "/etc/chromium/policies/managed/kiosk.json";
        group = user;
        mode = "0440";
        restartUnits = cageUnit;
        content = builtins.toJSON {
          HttpHeaderInjection = lib.singleton {
            patterns = [
              "https://.${host}:443"
              "wss://.${host}:443"
            ];
            headers = lib.singleton {
              name = "X-Kiosk-Key";
              value = config.sops.placeholder.home_assistant_key;
            };
          };
        };
      };
    };
}
