{ pkgs, host }:
let
  hosts = (import ../../../../panix.nix).fleet.infrastructure.nixosConfigurations;
  r = host.my.router;
in
assert hosts.router-01.autoRollback;
assert hosts.router-01.nix.buildCommand == hosts.vm-01.nix.buildCommand;
assert r.mode == "standalone" && r.node == "router-01";
assert host.systemd.network.links."10-router-wan".matchConfig.MACAddress == r.macAddresses.wan;
assert host.systemd.network.links."10-router-lan".matchConfig.MACAddress == r.macAddresses.lan;
assert host.services.qemuGuest.enable && !host.services.spice-vdagentd.enable;
assert host.users.users.root.openssh.authorizedKeys.keys != [ ];
assert !host.services.openssh.settings.PasswordAuthentication;
assert !host.services.openssh.settings.KbdInteractiveAuthentication;
assert host.sops.secrets.admin_hashedPassword.neededForUsers;
assert host.users.users.admin.hashedPasswordFile == host.sops.secrets.admin_hashedPassword.path;
assert builtins.elem "wheel" host.users.users.admin.extraGroups;
assert !host.my.nixCache.builder && !host.my.secrets.useTpm;
assert
  builtins.attrNames host.sops.secrets == [
    "admin_hashedPassword"
    "nix_cache_aws_credentials"
  ];
assert builtins.elem "/etc/ssh/ssh_host_ed25519_key" host.sops.age.sshKeyPaths;
assert !host.networking.useDHCP && !host.networking.networkmanager.enable;
pkgs.runCommand "router-preflight" { nativeBuildInputs = [ pkgs.jq ]; } ''
  cp ${../wan.sh} wan.sh
  cp ${../test-wan.sh} test-wan.sh
  bash test-wan.sh
  touch "$out"
''
