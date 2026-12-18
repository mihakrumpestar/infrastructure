{ ... }:
{
  home.autostart = {
    homeManager =
      {
        config,
        lib,
        osConfig,
        ...
      }:
      let
        # Use the desktop files from the user's configured packages, including wrappers.
        applications = "${config.home.path}/share/applications";
        netbird = osConfig.services.netbird;
      in
      {
        options.my.home.fullAutostart.enable = lib.mkEnableOption "additional desktop apps at login";

        config.xdg.autostart = {
          enable = true;
          readOnly = true;
          entries = [
            "${applications}/org.kde.yakuake.desktop"
            "${applications}/librewolf.desktop"
            "${applications}/org.keepassxc.KeePassXC.desktop"
          ]
          ++ lib.optionals config.my.home.fullAutostart.enable [
            "${applications}/codium.desktop"
            "${applications}/md.obsidian.Obsidian.desktop"
            "${applications}/superproductivity.desktop"
            "${applications}/openchamber.desktop"
          ]
          # Replace the tray's self-generated entry, which pins a versioned store path.
          ++ lib.optional netbird.ui.enable "${netbird.clients.netbird.wrapper}/share/applications/netbird.desktop";
        };
      };
  };
}
