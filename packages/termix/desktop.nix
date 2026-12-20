{
  lib,
  stdenvNoCC,
  fetchurl,
  dpkg,
  desktop-file-utils,
  buildFHSEnv,
}:
let
  version = "26.12.1";
  app = stdenvNoCC.mkDerivation {
    pname = "termix-desktop-unwrapped";
    inherit version;

    src = fetchurl {
      url = "https://github.com/Termix-SSH/Termix/releases/download/v${version}/termix_linux_x64_deb.deb";
      hash = "sha256-BGoZHGkpoBKav5WJqbYh0T+0qewCoyGNCs0qHlGIxFk=";
    };

    nativeBuildInputs = [
      dpkg
      desktop-file-utils
    ];
    dontUnpack = true;
    # Termix verifies the bundled plugin runtime against its own manifest.
    dontFixup = true;
    installPhase = ''
      runHook preInstall
      dpkg-deb -x "$src" .
      mkdir -p "$out"
      mv opt/Termix "$out/termix"
      mv usr/share "$out/share"
      substituteInPlace "$out/share/applications/termix.desktop" \
        --replace-fail /opt/Termix/termix termix-desktop
      desktop-file-validate "$out/share/applications/termix.desktop"
      runHook postInstall
    '';
  };
in
buildFHSEnv {
  pname = "termix-desktop";
  inherit version;
  runScript = "${app}/termix/termix";
  extraInstallCommands = ''
    ln -s ${app}/share "$out/share"
  '';

  targetPkgs =
    pkgs: with pkgs; [
      alsa-lib
      at-spi2-core
      cairo
      cups
      dbus
      expat
      glib
      gsettings-desktop-schemas
      gtk3
      libgbm
      libGL
      libsecret
      libx11
      libxcb
      libxcomposite
      libxdamage
      libxext
      libxfixes
      libxkbcommon
      libxrandr
      nspr
      nss
      pango
      stdenv.cc.cc.lib
      udev
      vulkan-loader
      wayland
      xdg-utils
    ];

  # The plugin jail permits /usr/lib64, not symlinks into the Nix store.
  # Give its Node runtime only the loader and libraries it actually needs.
  extraBuildCommands = ''
    for soname in ld-linux-x86-64.so.2 libatomic.so.1 libc.so.6 libdl.so.2 \
        libgcc_s.so.1 libm.so.6 libpthread.so.0 libstdc++.so.6; do
      dest="$out/usr/lib64/$soname"
      cp --remove-destination "$(readlink -f "$dest")" "$dest"
    done
  '';

  meta = {
    description = "Desktop client for Termix, with local and linked workspaces";
    homepage = "https://github.com/Termix-SSH/Termix";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
