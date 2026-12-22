{
  home,
  inputs,
  sopsFile,
  ...
}:
{
  home.llm = {
    includes = [
      home.llm-agent
      home.llm-ui
    ];

    homeManager = _: {
      imports = [ "${inputs.infrastructure-secrets}/modules/home/opencode.nix" ];

      sops.secrets.llm_agent_env = {
        sopsFile = sopsFile "krumpy-miha";
        key = "llm/agent_env";
      };
    };
  };
}
