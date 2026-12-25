{ buildGoModule, lib }:
buildGoModule {
  pname = "router-dashboard";
  version = "1.0.0";
  src = ./.;
  vendorHash = "sha256-JUX+Sg5e3BkoG5id+cBz75gHq/vHIdmi8VheHgnJQQM=";
  env.CGO_ENABLED = "0";
  ldflags = [
    "-s"
    "-w"
  ];
  meta = {
    description = "Read-only router status collector and live dashboard";
    mainProgram = "router-dashboard";
    platforms = lib.platforms.linux;
  };
}
