{
  lib,
  stdenvNoCC,
  fetchurl,
  nodejs_24,
  versionCheckHook,
}:
let
  version = "1.4.0";
in
stdenvNoCC.mkDerivation {
  pname = "termix-cli";
  inherit version;

  src = fetchurl {
    url = "https://registry.npmjs.org/@termix-ssh/cli/-/cli-${version}.tgz";
    hash = "sha256-uUUVoNIec9F4j2N0DKjA9+sNA1cTI00KnaKS3b20yoU=";
  };

  buildInputs = [ nodejs_24 ];

  # Termix 26.12.1 returns an object, not an array, from /users/auth/methods.
  # https://github.com/Termix-SSH/CLI/blob/v1.4.0/src/commands/login.ts
  postPatch = ''
    substituteInPlace dist/index.js \
      --replace-fail 'const methods = await client.request({' 'const { methods } = await client.request({'
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 dist/index.js "$out/libexec/termix/index.mjs"
    mkdir -p "$out/bin"
    ln -s "$out/libexec/termix/index.mjs" "$out/bin/termix"
    runHook postInstall
  '';

  doInstallCheck = stdenvNoCC.buildPlatform.canExecute stdenvNoCC.hostPlatform;
  nativeInstallCheckInputs = [ versionCheckHook ];

  meta = {
    description = "Command-line client for Termix servers";
    mainProgram = "termix";
    homepage = "https://github.com/Termix-SSH/CLI";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
  };
}
