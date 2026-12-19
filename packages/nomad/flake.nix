{
  description = "Nomad from HashiCorp's official Linux release";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfreePredicate = pkg: nixpkgs.lib.getName pkg == "nomad";
      };
    in
    {
      packages.${system}.default = pkgs.callPackage ./package.nix { };
    };
}
