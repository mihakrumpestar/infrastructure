{
  description = "Termix desktop and command-line clients from official Linux releases";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      packages.${system} = rec {
        termix-cli = pkgs.callPackage ./cli.nix { };
        termix-desktop = pkgs.callPackage ./desktop.nix { };
        default = termix-desktop;
      };
    };
}
