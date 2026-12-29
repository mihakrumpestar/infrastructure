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
      home.t3code # Experimental
    ];

    homeManager =
      { config, ... }:
      let
        brokerDir = "context7-account-broker";
      in
      {
        imports = [ "${secrets}/modules/home/opencode.nix" ];

        sops.secrets.llm_agent_env = {
          sopsFile = sopsFile "krumpy-miha";
          key = "llm/agent_env";
        };

        # One encrypted JSON string: {"version":1,"accounts":[{"name":"main","apiKey":"…"}]}.
        # Edit it in SOPS, not with `accounts add`, which would replace the symlink.
        sops.secrets.context7_accounts = {
          sopsFile = sopsFile "krumpy-miha";
          key = "llm/context7_accounts";
          path = "${config.xdg.configHome}/${brokerDir}/accounts.json";
        };

        # The broker requires an owner-only directory before sops-nix links the file.
        systemd.user.services.sops-nix.Service = {
          ConfigurationDirectory = brokerDir;
          ConfigurationDirectoryMode = "0700";
        };
      };
  };
}
