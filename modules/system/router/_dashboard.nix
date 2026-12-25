{
  config,
  lib,
  pkgs,
  ...
}:
let
  r = config.my.router;
  ui = r.dashboard;
  management = lib.findFirst (z: z.management) null (builtins.attrValues r.zones);
  shared = ui.activeDomain != null;
  endpoints = {
    management = {
      inherit (ui) domain;
      address = management.addresses.${r.node};
    };
  }
  // lib.optionalAttrs shared {
    active = {
      domain = ui.activeDomain;
      address = management.vip;
    };
  };
  listen = endpoint: "${endpoint.address}:${toString ui.port}";
  cert = config.security.acme.certs.${ui.domain};
  backend = "127.0.0.1:9187";
  dashboard = lib.getExe (pkgs.callPackage ./_dashboard/package.nix { });
  dhcpZones = lib.filterAttrs (_: z: z.dhcp != null) r.zones;
  snapshotConfig = pkgs.writeText "router-dashboard.json" (
    builtins.toJSON {
      inherit (r)
        node
        mode
        failureRounds
        recoverySeconds
        selectorSeconds
        lanInterfaces
        ;
      subnets = map (s: s.subnet) (
        builtins.attrValues r.zones ++ r.paths ++ lib.optional (r.sync != null) r.sync
      );
      paths = map (p: {
        inherit (p)
          name
          interface
          gateway
          priority
          ;
        sqm = if p.sqm == null then null else { inherit (p.sqm) downloadKbit uploadKbit; };
      }) r.paths;
      dhcp = {
        enabled = dhcpZones != { };
        reservations = lib.concatLists (
          lib.mapAttrsToList (
            zone: z: map (reservation: reservation // { inherit zone; }) z.dhcp.reservations
          ) dhcpZones
        );
      };
      dns = {
        inherit (r) localDomain localZones;
        forwarders = map (f: "${f.address} (${f.tlsName})") r.dnsForwarders;
        encrypted = true;
        policies = builtins.attrNames r.dnsPolicyZones ++ lib.optional (r.urlhausFile != null) "urlhaus";
        overrides = builtins.length (builtins.attrNames r.dnsOverrides);
        blocked = builtins.length (lib.unique r.blockedDomains);
      };
      firewall.forwards = r.portForwards;
      inspection.mode = r.inspection;
    }
  );
in
{
  config = lib.mkIf (ui != null) {
    assertions = [
      {
        assertion = cert.dnsProvider != null;
        message = "router: configure DNS-01 for the dashboard certificate, without a public HTTP listener.";
      }
      {
        assertion = !(builtins.elem ui.port ([ 53 ] ++ config.services.openssh.ports));
        message = "router: the dashboard port must be distinct from SSH and DNS.";
      }
      {
        assertion = ui.activeDomain != ui.domain;
        message = "router: active and per-node dashboards need distinct names.";
      }
    ];
    # A specific local record wins even beneath a split-DNS redirect.
    my.router.dnsOverrides = builtins.listToAttrs (
      map (e: {
        name = e.domain;
        value = e.address;
      }) (builtins.attrValues endpoints)
    );
    security.acme.certs.${ui.domain} = {
      group = config.services.traefik.group;
      extraDomainNames = lib.optional shared ui.activeDomain;
      # Start on first issuance as well as replacing a renewed certificate.
      postRun = "systemctl --no-block restart traefik.service";
    };
    # FreeBind is per socket: the standby can be ready before VRRP assigns
    # the VIP, without a wildcard listener or global ip_nonlocal_bind.
    systemd.sockets = lib.mapAttrs' (
      name: endpoint:
      lib.nameValuePair "router-${name}" {
        unitConfig.ConditionPathExists = "${cert.directory}/acme-success";
        listenStreams = [ (listen endpoint) ];
        socketConfig = {
          Service = "traefik.service";
          FileDescriptorName = name;
          FreeBind = true;
        };
      }
    ) endpoints;
    systemd.services.traefik = {
      requires = map (name: "router-${name}.socket") (builtins.attrNames endpoints);
      after = [ "acme-${ui.domain}.service" ];
      wants = [ "acme-${ui.domain}.service" ];
      # Never offer authentication under the bootstrap certificate.
      unitConfig.ConditionPathExists = "${cert.directory}/acme-success";
      serviceConfig.RestartSec = "5s";
      startLimitIntervalSec = lib.mkForce 0;
    };
    services.traefik = {
      enable = true;
      staticConfigOptions = {
        global.checkNewVersion = false;
        entryPoints = lib.mapAttrs (_: endpoint: { address = listen endpoint; }) endpoints;
      };
      dynamicConfigOptions = {
        tls = {
          certificates = [
            {
              certFile = "${cert.directory}/fullchain.pem";
              keyFile = "${cert.directory}/key.pem";
            }
          ];
          options.default.sniStrict = true;
        };
        http = {
          routers = lib.mapAttrs (name: endpoint: {
            rule = "Host(`${endpoint.domain}`)";
            entryPoints = [ name ];
            tls.options = "default";
            middlewares = [
              "headers"
              "limit"
              "login"
            ];
            service = "dashboard";
          }) endpoints;
          middlewares = {
            login.basicAuth = {
              usersFile = ui.basicAuthFile;
              removeHeader = true;
            };
            limit.rateLimit = {
              average = 2;
              burst = 16;
            };
            headers.headers = {
              customResponseHeaders.Cache-Control = "no-store";
              contentSecurityPolicy = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";
              contentTypeNosniff = true;
              referrerPolicy = "no-referrer";
            };
          };
          services.dashboard.loadBalancer.servers = [ { url = "http://${backend}"; } ];
        };
      };
    };

    # Keep the HTTP reader separate from both network privileges and TLS secrets.
    users.groups.router-dashboard = { };
    systemd.services.router-dashboard-http = {
      description = "Serve the router dashboard and live event stream on loopback";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = "${dashboard} serve ${backend}";
        Restart = "on-failure";
        DynamicUser = true;
        Group = "router-dashboard";
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [ "AF_INET" ];
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        PrivateDevices = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        MemoryMax = "96M";
      };
    };
    systemd.services.router-dashboard = {
      description = "Collect a local read-only router dashboard snapshot";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = "${dashboard} collect ${snapshotConfig}";
        Restart = "always";
        RestartSec = "1s";
        Group = "router-dashboard";
        RuntimeDirectory = "router-dashboard";
        RuntimeDirectoryMode = "0750";
        UMask = "0027";
        CapabilityBoundingSet = [
          "CAP_NET_ADMIN"
          "CAP_DAC_READ_SEARCH"
        ];
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_NETLINK"
        ];
        InaccessiblePaths = [
          "-/run/secrets"
          "-/run/secrets.d"
          "-/var/lib/acme"
          "-/etc/ssh"
        ];
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        PrivateDevices = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        RestrictNamespaces = true;
        MemoryMax = "96M";
      };
    };
  };
}
