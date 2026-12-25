{ pkgs, host }:
let
  hosts = (import ../../../../panix.nix).fleet.infrastructure.nixosConfigurations;
  r = host.my.router;
  machine = hosts.${host.networking.hostName};
  secrets = host.sops.secrets;
  dnsCredentials = builtins.attrValues host.security.acme.certs.${r.dashboard.domain}.credentialFiles;
  requiredFiles = [
    secrets.admin_hashedPassword.path
    secrets.nix_cache_aws_credentials.path
  ]
  ++ pkgs.lib.optionals (r.dashboard != null) ([ r.dashboard.basicAuthFile ] ++ dnsCredentials);
in
assert machine.autoRollback;
assert machine.nix.buildCommand == hosts.vm-01.nix.buildCommand;
assert r.mode == "standalone";
assert builtins.all (
  interface:
  let
    link = host.systemd.network.links."10-router-${interface}";
  in
  link.matchConfig.MACAddress == r.macAddresses.${interface} && link.linkConfig.Name == interface
) (builtins.attrNames r.macAddresses);
assert host.services.qemuGuest.enable && !host.services.spice-vdagentd.enable;
assert host.users.users.root.openssh.authorizedKeys.keys != [ ];
assert !host.services.openssh.settings.PasswordAuthentication;
assert !host.services.openssh.settings.KbdInteractiveAuthentication;
assert host.sops.secrets.admin_hashedPassword.neededForUsers;
assert host.users.users.admin.hashedPasswordFile == host.sops.secrets.admin_hashedPassword.path;
assert builtins.elem "wheel" host.users.users.admin.extraGroups;
assert !host.my.nixCache.builder && !host.my.secrets.useTpm;
assert
  builtins.sort builtins.lessThan (map (s: s.path) (builtins.attrValues secrets))
  == builtins.sort builtins.lessThan requiredFiles;
assert
  r.dashboard == null
  || builtins.all (
    s:
    if s.path == r.dashboard.basicAuthFile then
      s.group == host.services.traefik.group
      && s.mode == "0440"
      && builtins.elem "traefik.service" s.restartUnits
    else
      !(builtins.elem s.path dnsCredentials) || s.mode == "0400"
  ) (builtins.attrValues secrets);
assert builtins.elem "/etc/ssh/ssh_host_ed25519_key" host.sops.age.sshKeyPaths;
assert !host.networking.useDHCP && !host.networking.networkmanager.enable;
pkgs.runCommand "router-preflight" { nativeBuildInputs = [ pkgs.jq ]; } ''
  cp ${../wan.sh} wan.sh
  cp ${../test-wan.sh} test-wan.sh
  bash test-wan.sh
  touch "$out"
''
