{ inputs, ... }:
{
  home.ssh = {
    homeManager =
      { ... }:
      {
        # Host aliases, agent identities and the corresponding Git profiles
        imports = [ "${inputs.infrastructure-secrets}/ssh" ];

        programs.ssh = {
          enable = true;
          enableDefaultConfig = false;
          settings = {
            local = {
              HostName = "localhost";
              User = "root";
              Port = 22222;
            };

            # Redirect ssh to github https since company firewalls usually block port 22.
            "github.com" = {
              HostName = "ssh.github.com";
              Port = 443;
              User = "git";
            };

            "*" = {
              # Don't offer unrelated keys from the agent.
              IdentitiesOnly = true;
              ForwardAgent = false;
              AddKeysToAgent = "no";
              Compression = false;
              ServerAliveInterval = 0;
              ServerAliveCountMax = 3;
              HashKnownHosts = false;
              UserKnownHostsFile = "~/.ssh/known_hosts";
              ControlMaster = "no";
              ControlPath = "~/.ssh/master-%r@%n:%p";
              ControlPersist = "no";
            };
          };
        };
      };
  };
}
