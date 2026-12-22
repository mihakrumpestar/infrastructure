{
  home,
  secrets,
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
      imports = [ "${secrets}/modules/home/opencode.nix" ];

      sops.secrets.llm_agent_env = {
        sopsFile = sopsFile "krumpy-miha";
        key = "llm/agent_env";
      };
    };
  };
}
