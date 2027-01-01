{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  dpkg,
  wrapGAppsHook3,
  cairo,
  dbus,
  gdk-pixbuf,
  glib,
  gst_all_1,
  gtk3,
  libayatana-appindicator,
  libsoup_3,
  rclone,
  wayland,
  webkitgtk_4_1,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "rclone-manager";
  version = "0.3.9";

  src = fetchurl {
    url = "https://github.com/Zarestia-Dev/rclone-manager/releases/download/v${finalAttrs.version}/rclone-manager-${finalAttrs.version}-linux-x64.deb";
    hash = "sha256-CIG6NQgMlrAlh1tA9ZuzJdtPxQrU8PWQiXIwwXhIZQ4=";
  };

  nativeBuildInputs = [
    autoPatchelfHook
    dpkg
    wrapGAppsHook3
  ];

  buildInputs = [
    cairo
    dbus
    gdk-pixbuf
    glib
    gst_all_1.gstreamer
    gtk3
    libsoup_3
    stdenv.cc.cc.lib
    wayland
    webkitgtk_4_1
  ];

  # Tauri loads the tray indicator dynamically.
  runtimeDependencies = [ libayatana-appindicator ];

  dontUnpack = true;
  installPhase = ''
    runHook preInstall
    dpkg-deb -x "$src" .
    mv usr "$out"
    runHook postInstall
  '';

  preFixup = ''
    gappsWrapperArgs+=(
      --prefix PATH : "${rclone}/bin"
      --prefix GST_PLUGIN_PATH_1_0 : "$out/lib/RClone Manager/gstreamer-1.0"
    )
  '';

  meta = {
    description = "Desktop interface for managing Rclone remotes and transfers";
    homepage = "https://github.com/Zarestia-Dev/rclone-manager";
    license = lib.licenses.gpl3Plus;
    mainProgram = "rclone-manager";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
