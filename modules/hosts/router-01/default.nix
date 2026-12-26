{
  config,
  den,
  inputs,
  secrets,
  sopsFile,
  ...
}:
let
  data = (import "${secrets}/secrets/data.nix").root;
  inherit (data.router-01) dashboardDomain;
  # Pin only each selected RPZ file in the router closure.
  hagezi = name: builtins.path { path = "${inputs.dns-hagezi}/rpz/${name}.txt"; };
in
{
  den.aspects.router-01 = {
    checks =
      { pkgs, ... }:
      import ../../system/router/_tests {
        inherit pkgs;
        host = config.flake.nixosConfigurations.router-01.config;
      };
    includes = [
      den.aspects.vm-guest
      den.aspects.router
    ];
    nixos = { config, ... }: {
      users.users.root.openssh.authorizedKeys.keys = [ data.ssh_authorized_keys.vms ];

      my.disks = {
        platform = "guest";
        bootDisk = "/dev/vda";
      };
      my.impermanence.enable = false;
      disko.devices.disk.system.imageSize = "32G";
      disko.imageBuilder = {
        imageFormat = "qcow2";
        useVirtualDevices = false;
      };

      sops.secrets = {
        dashboard_htpasswd = {
          sopsFile = sopsFile "router-01";
          group = config.services.traefik.group;
          mode = "0440";
          restartUnits = [ "traefik.service" ];
        };
        cloudflare_dns_token.sopsFile = sopsFile "router-01";
        router_switch_login.sopsFile = sopsFile "router-01";
        router_ap_login.sopsFile = sopsFile "router-01";
      };
      security.acme = {
        acceptTerms = true;
        certs.${dashboardDomain} = {
          dnsProvider = "cloudflare";
          credentialFiles.CF_DNS_API_TOKEN_FILE = config.sops.secrets.cloudflare_dns_token.path;
          # Check public TXT propagation outside our split-DNS namespace.
          dnsResolver = "${(builtins.head config.my.router.dnsForwarders).address}:53";
        };
      };
      my.router = {
        mode = "standalone";
        dashboard = {
          domain = dashboardDomain;
          activeDomain = data.router-01.activeDashboardDomain;
          basicAuthFile = config.sops.secrets.dashboard_htpasswd.path;
          devices = builtins.mapAttrs (
            _: device:
            removeAttrs device [
              "driver"
              "login"
            ]
            // {
              poll = {
                inherit (device) driver;
                interval = if device.kind == "access-point" then 5 else 15;
                credentialFile = config.sops.secrets.${device.login}.path;
              };
            }
          ) data.router-01.dashboardDevices;
        };
        inherit (data.router-01)
          macAddresses
          uplinks
          zones
          portForwards
          dnsOverrides
          blockedDomains
          allowedDomains
          ;
        urlhausFile = builtins.path { path = "${inputs.dns-adguard}/assets/filter_11.txt"; };
        dnsPolicyZones = {
          pro = hagezi "pro";
          # Full TIF is published as two complementary zones.
          tif-1 = hagezi "tif-1";
          tif-2 = hagezi "tif-2";

          # Independent content policies, not part of ad or threat filtering.
          gambling = hagezi "gambling";
          nsfw = hagezi "nsfw";
        };

        localDomain = "home.arpa";
        localZones = [ "localdomain" ];
        # Use unfiltered services. Unbound applies the site's blocklists and exceptions.
        dnsForwarders = [
          {
            address = "1.1.1.1";
            tlsName = "one.one.one.one";
          }
          {
            address = "9.9.9.10";
            tlsName = "dns10.quad9.net";
          }
        ];
        # Independent WAN health checks, never used to resolve client names.
        targets = [
          "1.1.1.1"
          "9.9.9.9"
        ];
        dnsProbes = true;
        administrators = [ ]; # All addresses on the management LAN.
        inspection = "block";
        rulesFile = "protocol-events";
        # Only promote specific protocol violations, not generic parser errors,
        # certificate warnings, ordinary heartbeats or resource limits.
        inspectSids = [
          224009 # DNS compression pointer loop
          2230012 # TLS heartbeat overflow
          2230013 # Invalid TLS heartbeat
          2230014 # Encrypted TLS heartbeat length mismatch
          2290011 # HTTP/2 header integer overflow
        ];
      };
    };
  };
}
