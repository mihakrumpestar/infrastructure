{ inputs, ... }:
{
  home.t3code = {
    nixos.my.impermanence.userDirectories = [ ".t3" ];

    homeManager =
      { pkgs, ... }:
      let
        t3code = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.t3code.override {
          # Use the providers on PATH, including the OpenCode pinned for OpenChamber.
          providerPackages = [ ];
        };
      in
      {
        home.packages = [ t3code.desktop ];

        programs.t3code = {
          enable = true;
          package = t3code;

          clientSettings.toolCallVisibility = "showAll";

          # Don't trigger SSH key prompts from background Git status refreshes.
          userSettings.backgroundActivity = {
            profile = "custom";
            overrides.automaticGitFetchInterval = 0;
          };
        };
      };
  };
}
