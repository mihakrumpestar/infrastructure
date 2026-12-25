{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  r = config.my.router;
  iface = types.strMatching "[a-zA-Z][a-zA-Z0-9._-]{0,14}";
  octet = "(0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])";
  ipPattern = "${octet}([.]${octet}){3}";
  ip = types.strMatching ipPattern;
  name = types.strMatching "[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?";
  label = "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?";
  domain = "${label}([.]${label})+";
  mac = types.strMatching "([0-9a-f]{2}:){5}[0-9a-f]{2}";
  unicastMac = types.strMatching "[0-9a-f][02468ace](:[0-9a-f]{2}){5}";
  required = type: mkOption { inherit type; };
  defaulted = type: default: mkOption { inherit type default; };
  transport = types.enum [
    "tcp"
    "udp"
  ];
  forwardPort = types.ints.between 1 65535;
  nodes = types.submodule {
    options = {
      router-01 = required ip;
      router-02 = required ip;
    };
  };
  segment = {
    subnet = required (types.strMatching "${ipPattern}/([1-9]|[12][0-9]|30)");
    addresses = required nodes;
  };
  tagged = {
    interface = required iface;
    vlan = required (types.ints.between 1 4094);
  };
  uplink = types.submodule (
    { config, ... }: {
      options = segment // {
        table = mkOption {
          type = types.ints.between 1 252;
          description = "Stable routing table ID and connection mark. Keep it unchanged when renaming or reordering an uplink.";
        };
        priority = mkOption {
          type = types.ints.positive;
          default = config.table;
          description = "Lower values take precedence for new connections.";
        };
        addresses = defaulted (types.nullOr nodes) null;
        gateway = required ip;
        vip = required ip;
        sqm = defaulted (types.nullOr (
          types.submodule {
            options = {
              downloadKbit = required types.ints.positive;
              uploadKbit = required types.ints.positive;
            };
          }
        )) null;
        source = mkOption {
          type = ip;
          readOnly = true;
          default = if config.addresses == null then config.vip else config.addresses.${r.node};
        };
      };
    }
  );
  dhcp = types.submodule {
    options = {
      start = required ip;
      end = required ip;
      # DHCP option 6 defaults to the zone's gateway (Unbound).
      dnsServer = defaulted (types.nullOr ip) null;
      reservations = defaulted (types.listOf (
        types.submodule {
          options = {
            mac = required mac;
            ip = required ip;
            hostname = required name;
          };
        }
      )) [ ];
    };
  };
  zone = types.submodule {
    options = segment // {
      interface = defaulted iface r.lan;
      vlan = defaulted (types.nullOr (types.ints.between 1 4094)) null;
      vip = required ip;
      management = defaulted types.bool false;
      internet = defaulted types.bool false;
      dhcp = defaulted (types.nullOr dhcp) null;
    };
  };
in
{
  imports = [
    ./_network.nix
    ./_firewall.nix
    ./_sqm.nix
    ./_wan.nix
    ./_services.nix
    ./_ha.nix
    ./_inspection.nix
    ./_trial.nix
  ];

  options.my.router = {
    mode = mkOption {
      type = types.enum [
        "standalone"
        "ha"
      ];
      default = "standalone";
      description = "Standalone owns its gateway addresses directly. HA uses VRRP, a dedicated sync VLAN and per-node probe addresses.";
    };
    node = mkOption {
      type = types.enum [
        "router-01"
        "router-02"
      ];
      default = config.networking.hostName;
    };
    wan = defaulted iface "wan0";
    lan = defaulted iface "lan0";
    macAddresses = defaulted (types.nullOr (
      types.submodule {
        options = {
          wan = required unicastMac;
          lan = required unicastMac;
        };
      }
    )) null;
    uplinks = mkOption {
      type = types.attrsOf uplink;
      description = "Named IPv4 uplinks sharing the WAN device, each with its own gateway and routing table.";
    };
    # Derive the order once. Attribute name ordering must not set the WAN policy.
    paths = mkOption {
      internal = true;
      readOnly = true;
      type = types.listOf types.raw;
      default = builtins.sort (a: b: a.priority < b.priority) (
        lib.mapAttrsToList (name: u: u // { inherit name; }) r.uplinks
      );
    };
    zones = required (types.attrsOf zone);
    portForwards = mkOption {
      description = "Forward an uplink's TCP or UDP port to a static address in a LAN zone. The destination port defaults to the public port.";
      default = [ ];
      type = types.listOf (
        types.submodule (
          { config, ... }:
          {
            options = {
              # Never move an exposed service just because WAN preference changed.
              uplink = required (types.enum (builtins.attrNames r.uplinks));
              zone = defaulted name "home";
              protocol = required transport;
              port = required forwardPort;
              destination = required ip;
              destinationPort = defaulted forwardPort config.port;
            };
          }
        )
      );
    };
    sync = defaulted (types.nullOr (types.submodule { options = segment // tagged; })) null;
    targets = defaulted (types.listOf ip) [
      "1.1.1.1"
      "9.9.9.9"
    ];
    # Only enable when the configured probe targets serve DNS over UDP and TCP.
    dnsProbes = defaulted types.bool false;
    failureRounds = defaulted (types.ints.between 1 60) 3;
    recoverySeconds = defaulted (types.ints.between 1 3600) 30;
    # Empty means the entire management zone, never another zone or WAN.
    administrators = defaulted (types.listOf ip) [ ];
    # Redirect the whole subtree, with the most specific mapping winning.
    dnsOverrides = defaulted (types.addCheck (types.attrsOf ip) (
      records: builtins.all (key: builtins.match domain key != null) (builtins.attrNames records)
    )) { };
    dnsPolicyZones = defaulted (types.addCheck (types.attrsOf types.path) (
      zones: builtins.all (key: builtins.match label key != null) (builtins.attrNames zones)
    )) { };
    urlhausFile = defaulted (types.nullOr types.path) null;
    # Exceptions apply to downloaded lists only, not explicit local blocks.
    allowedDomains = defaulted (types.listOf (types.strMatching "([*][.])?${domain}")) [ ];
    blockedDomains = defaulted (types.listOf (types.strMatching domain)) [ ];
    blockedAddresses = defaulted (types.listOf ip) [ ];
    inspection = defaulted (types.enum [
      "off"
      "alert"
      "block"
    ]) "off";
    rulesFile = defaulted (types.nullOr types.path) null;
    inspectSids = defaulted (types.listOf types.ints.positive) [ ];
    # Explicit, directional exceptions. Return traffic uses connection state.
    permits = defaulted (types.listOf (
      types.submodule {
        options = {
          from = required name;
          to = required name;
          protocol = required transport;
          port = required types.port;
          destination = required ip;
        };
      }
    )) [ ];
  };

  config.assertions =
    import ./_validate.nix { inherit lib r; }
    ++ lib.optional (r.macAddresses != null) {
      assertion =
        r.macAddresses.wan != r.macAddresses.lan
        && !(builtins.elem "00:00:00:00:00:00" (builtins.attrValues r.macAddresses));
      message = "Router WAN and LAN need distinct, nonzero unicast MAC addresses.";
    };
  config.systemd.network.links = lib.mkIf (r.macAddresses != null) {
    "10-router-wan" = {
      matchConfig.MACAddress = r.macAddresses.wan;
      linkConfig.Name = r.wan;
    };
    "10-router-lan" = {
      matchConfig.MACAddress = r.macAddresses.lan;
      linkConfig.Name = r.lan;
    };
  };
  # A first-boot crash can leave nonempty but unreadable host keys. The
  # generator skips those on reboot. Flush once after key generation,
  # before sshd offers the new identity to management clients.
  config.systemd.services.sshd-keygen.postStart = lib.mkIf config.services.openssh.generateHostKeys ''
    ${pkgs.coreutils}/bin/sync -f /etc/ssh
  '';
  config.services.openssh = {
    enable = true;
    openFirewall = lib.mkForce false;
    ports = lib.mkForce [ 22222 ];
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
      X11Forwarding = false;
    };
  };
}
