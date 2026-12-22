{
  description = "deployment flake";

  inputs = {
    self.submodules = true;

    # DeterminateSystems/nixpkgs-weekly updates weekly with 1 week cooldown period, to mitigate supply chain attacks
    nixpkgs.url = "https://flakehub.com/f/DeterminateSystems/nixpkgs-weekly/0.1"; # github:NixOS/nixpkgs/nixos-unstable

    nur = {
      url = "github:nix-community/NUR";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    den.url = "github:denful/den"; # Does not have nixpkgs
    import-tree.url = "github:denful/import-tree"; # Does not have nixpkgs

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    impermanence = {
      url = "github:mihakrumpestar/impermanence/fix-initrd-user-permissions";
      inputs = {
        nixpkgs.follows = ""; # Only used for dev
        home-manager.follows = ""; # Only used for dev
      };
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    stylix = {
      url = "github:danth/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      #inputs.nixpkgs.follows = "nixpkgs"; # Using different nixpkgs broke home-manager, so we should not override it with our own
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote"; # Using the master branch instead of recommended v1.0.0
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Every nixpkgs revision behind one input, for exact-version package pins
    # (see the pinOverlay in modules/den.nix). Fetches nixpkgs revisions
    # itself, so it has no nixpkgs input to follow.
    multiverse.url = "github:fzakaria/nixpkgs-multiverse";

    nix-vscode-extensions = {
      url = "github:nix-community/nix-vscode-extensions";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    obsidian-extensions = {
      url = "github:karaolidis/nix-obsidian-extensions";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Keep its own nixpkgs
    openchamber.url = "github:openchamber/openchamber";

    # Local

    #consul-cni.url = "./packages/consul-cni";

    #github-desktop = {
    #  url = "./packages/github-desktop";
    #  inputs.nixpkgs.follows = "nixpkgs";
    #};

    mutable-file.url = "./lib/mutable-file";

    nomad = {
      url = "./packages/nomad";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    opencode-plugins = {
      url = "./lib/opencode-plugins";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    termix = {
      url = "./packages/termix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    virtualhere = {
      url = "./packages/virtualhere";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Android automation for the agent setup: source of the u2cli skill, which
    # follows the same upstream the uvx wrapper in modules/home/llm/agent.nix
    # installs.
    uiautomator2 = {
      url = "github:openatx/uiautomator2";
      flake = false;
    };

    # CDP skill + CLI for browser
    browser-harness-js = {
      url = "github:browser-use/browser-harness-js";
      flake = false;
    };

    # Skills

    mattpocock-skills = {
      url = "github:mattpocock/skills";
      flake = false;
    };

    archify = {
      url = "github:tt-a1i/archify";
      flake = false;
    };

    security-audit-skill = {
      url = "github:cloudflare/security-audit-skill";
      flake = false;
    };
  };

  outputs =
    inputs:
    let
      # The gitlink pins the private checkout. Give it its own source path so
      # unrelated public edits don't invalidate every private reference.
      privateRoot =
        if builtins.pathExists ./secrets/secrets/data.nix then
          builtins.path {
            path = ./secrets;
            name = "source";
          }
        else
          throw "Missing private configuration. Run git submodule update --init -- secrets in an authorized checkout.";

      den =
        (inputs.nixpkgs.lib.evalModules {
          modules = [ (inputs.import-tree ./modules) ];
          specialArgs = {
            inputs = inputs // {
              infrastructure-secrets = privateRoot;
            };
            # SOPS manifests should reference the encrypted file, not its entire repository.
            sopsFile = tier: builtins.path { path = "${privateRoot}/secrets/sops/${tier}.yaml"; };
          };
        }).config;
    in
    {
      inherit (den.flake) nixosConfigurations checks;
      packages.x86_64-linux.nomad = inputs.nomad.packages.x86_64-linux.default;
    };
}
