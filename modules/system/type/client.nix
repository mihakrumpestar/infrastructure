{ den, inputs, ... }:
let
  data = (import "${inputs.infrastructure-secrets}/secrets/data.nix").root;
in
{
  den.aspects.client = {
    includes = [
      den.aspects.plasma
      den.aspects.peripherals
    ];
    nixos =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        # Networking
        networking.networkmanager = {
          enable = true;

          # OpenVPN support for the NM clients
          plugins = [ pkgs.networkmanager-openvpn ];
        };

        # Clear the vendor oneshot's `nm-online -s` before waiting for the
        # first connection, otherwise systemd runs both waits in sequence.
        systemd.services.NetworkManager-wait-online.serviceConfig.ExecStart = lib.mkForce [
          ""
          "${config.networking.networkmanager.package}/bin/nm-online -q"
        ];

        users.users.root.openssh.authorizedKeys.keys = [
          data.ssh_authorized_keys.client
        ];
      };
  };
}
