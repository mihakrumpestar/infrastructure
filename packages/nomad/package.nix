{
  lib,
  stdenvNoCC,
  fetchurl,
  unzip,
}:
let
  version = "2.1.1";
in
stdenvNoCC.mkDerivation {
  pname = "nomad";
  inherit version;

  src = fetchurl {
    url = "https://releases.hashicorp.com/nomad/${version}/nomad_${version}_linux_amd64.zip";
    hash = "sha256-BzCE92kP2up1b/Hv+LZpslw6bBd3jxmuDEdgaXPtPzk=";
  };
  nativeBuildInputs = [ unzip ];
  sourceRoot = ".";

  installPhase = ''
    runHook preInstall
    install -Dm755 nomad "$out/bin/nomad"
    install -Dm644 LICENSE.txt "$out/share/licenses/nomad/LICENSE.txt"
    runHook postInstall
  '';

  meta = {
    description = "Distributed workload orchestrator from HashiCorp";
    mainProgram = "nomad";
    homepage = "https://developer.hashicorp.com/nomad";
    license = lib.licenses.bsl11;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
