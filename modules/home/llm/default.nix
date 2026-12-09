{ home, inputs, ... }:
{
  home.llm = {
    includes = [
      home.llm-agent
      home.llm-ui
    ];

    homeManager = _: {
      imports = [ "${inputs.infrastructure-secrets}/modules/home/opencode.nix" ];

      sops.secrets.llm_agent_env = {
        sopsFile = "${inputs.infrastructure-secrets}/secrets/sops/krumpy-miha.yaml";
        key = "llm/agent_env";
      };
    };
  };
}
