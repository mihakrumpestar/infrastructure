{ pkgs, lib }:
let
  # Fixed manifest keys keep toolbar and native-messaging IDs stable across rebuilds.
  buildExtension =
    src: variable: settings:
    let
      manifest = lib.importJSON (src + "/manifest.json");
    in
    pkgs.runCommand "helium-${baseNameOf src}" { } ''
      mkdir -p "$out/icons"
      cp ${src}/*.* "$out/"
      # Chromium requires raster icons. Render the sizes declared in the manifest.
      for size in ${lib.concatStringsSep " " (builtins.attrNames manifest.icons)}; do
        ${pkgs.resvg}/bin/resvg --width "$size" ${src}/icons/icon.svg "$out/icons/$size.png"
      done
      ${lib.optionalString (variable != null) ''
        cat > "$out/settings.js" <<'EOF'
        globalThis.${variable} = ${builtins.toJSON settings};
        EOF
      ''}
    '';

  dragScroll = {
    id = "bopfneejeepijcpfkdgkckaopfmlcbca";
    package = buildExtension ./drag-scroll null null;
  };
  tabBackups = {
    id = "cdgbmdklegndplflpfjiibaeioenmcgg";
    package = buildExtension ./tab-backups "tabBackupSettings" { intervalMinutes = 60; };
  };

  # The downloads API can prompt even for scheduled saves.
  writer = pkgs.writeShellScript "helium-tab-backups" ''
    exec ${pkgs.python3}/bin/python3 -I ${./tab-backup-host.py} "$@"
  '';
  offlineTranslate = {
    id = "cgbjgjgjihjfbpppnjbeaagjebhedfnk";
    package = buildExtension ./offline-translate null null;
  };
  translator = import ./_translator.nix { inherit pkgs lib; };
  nativeHost =
    extension: name: description: executable:
    pkgs.writeTextFile {
      name = "${name}-host";
      destination = "/etc/chromium/native-messaging-hosts/${name}.json";
      text = builtins.toJSON {
        inherit name description;
        path = toString executable;
        type = "stdio";
        allowed_origins = [ "chrome-extension://${extension.id}/" ];
      };
    };
in
{
  extensions = [
    dragScroll
    tabBackups
    offlineTranslate
  ];
  nativeHosts = [
    (nativeHost tabBackups "org.helium.tab_backups" "Write rotating Helium tab backups" writer)
    (nativeHost offlineTranslate "org.helium.translate" "Translate page text locally" translator)
  ];
}
