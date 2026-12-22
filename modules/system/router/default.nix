{ config, ... }:
{
  den.aspects.router = {
    nixos = { config, ... }: {
      imports = [ ./_module.nix ];

      # Only the isolated VM tests may exercise paired operation for now.
      assertions = [
        {
          assertion = config.my.router.mode != "ha";
          message = "Router HA requires independent fencing and safe single-client DHCP recovery before deployment.";
        }
      ];
    };

    checks =
      { pkgs, ... }:
      import ./_tests {
        inherit pkgs;
        host = config.flake.nixosConfigurations.router-01.config;
      };
  };
}
