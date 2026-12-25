{
  config,
  lib,
  pkgs,
  ...
}:
let
  r = config.my.router;
  ha = r.mode == "ha";
  keaHa = ha && r.sync != null;
  zones = builtins.attrValues r.zones;
  management = builtins.head (builtins.filter (z: z.management) zones);
  clients = builtins.filter (z: z.dhcp != null) zones;
  nodes =
    if ha then
      [
        r.ha.primary
        r.ha.standby
      ]
    else
      [ r.node ];

  subnet = z: {
    id = z.dhcp.subnetId;
    valid-lifetime = z.dhcp.leaseSeconds;
    inherit (z) subnet interface;
    pools = [ { pool = "${z.dhcp.start} - ${z.dhcp.end}"; } ];
    reservations = map (host: {
      hw-address = host.mac;
      ip-address = host.ip;
      inherit (host) hostname;
    }) z.dhcp.reservations;
    option-data = [
      {
        name = "routers";
        data = z.vip;
      }
      {
        name = "domain-name-servers";
        data = if z.dhcp.dnsServer == null then z.vip else z.dhcp.dnsServer;
      }
      {
        name = "domain-name";
        data = r.localDomain;
      }
    ];
  };
  hookDir = "${config.services.kea.package}/lib/kea/hooks";
  leaseSync = {
    this-server-name = r.node;
    mode = "hot-standby";
    heartbeat-delay = 1000;
    max-response-delay = 5000;
    # Kea 3.2 uses a strict ">" comparison: two distinct clients must go
    # unanswered. Zero would promote on sync loss alone. This is not fencing.
    max-unacked-clients = 1;
    max-ack-delay = 3000;
    multi-threading = {
      enable-multi-threading = true;
      http-dedicated-listener = true;
    };
    peers = map (name: {
      inherit name;
      url = "http://${r.sync.addresses.${name}}:8000/";
      role = if name == r.ha.primary then "primary" else "standby";
      auto-failover = true;
    }) nodes;
  };
  record = name: ip: ''"${name}.${r.localDomain}. IN A ${ip}"'';
  filtering = r.dnsPolicyZones != { } || r.urlhausFile != null;
  # RPZ owners are relative to the policy zone, not absolute DNS names.
  header = ''
    $TTL 1800
    @ IN SOA localhost. root.localhost. 1 60 60 3600 60
    @ IN NS localhost.
  '';
  allow = pkgs.writeText "router-allow.rpz" (
    header
    + lib.concatMapStringsSep "\n" (domain: "${domain} CNAME rpz-passthru.") (
      lib.unique r.allowedDomains
    )
    + "\n"
  );
  # Only URLhaus needs converting. Reject a changed feed format rather than
  # interpreting arbitrary Adblock syntax as DNS records.
  urlhaus = pkgs.runCommand "router-urlhaus.rpz" { source = r.urlhausFile; } ''
    export LC_ALL=C
    cat > "$out" <<'ZONE'
    ${header}
    ZONE
    ${pkgs.gawk}/bin/gawk '
      /^!|^[[:space:]]*$/ { next }
      match($0, /^\|\|([a-zA-Z0-9_-]{1,63}(\.[a-zA-Z0-9_-]{1,63})+)\^$/, rule) && length(rule[1]) <= 235 {
        domain = tolower(rule[1])
        print domain " CNAME ."
        print "*." domain " CNAME ."
        count++
        next
      }
      { print "Invalid URLhaus rule on line " NR > "/dev/stderr"; exit 1 }
      END { if (!count) exit 1 }
    ' "$source" >> "$out"
  '';
in
{
  services.kea.dhcp4 = {
    enable = clients != [ ];
    settings = {
      interfaces-config = {
        # Raw DHCP bypasses the IP firewall. Never use a wildcard, or
        # listen twice on an interface while its gateway VIP is present.
        interfaces = map (z: "${z.interface}/${z.addresses.${r.node}}") clients;
        service-sockets-require-all = true;
      };
      lease-database = {
        type = "memfile";
        persist = true;
        name = "/var/lib/kea/dhcp4.leases";
      };
      subnet4 = map subnet clients;
    }
    // lib.optionalAttrs keaHa {
      multi-threading.enable-multi-threading = true;
      hooks-libraries = [
        { library = "${hookDir}/libdhcp_lease_cmds.so"; }
        {
          library = "${hookDir}/libdhcp_ha.so";
          parameters.high-availability = [ leaseSync ];
        }
      ];
    };
  };
  systemd.services.kea-dhcp4-server = lib.mkIf (clients != [ ]) {
    aliases = [ "kea-dhcp4.service" ];
    # network-online does not wait for each tagged address on these guests.
    serviceConfig = {
      ExecStartPre = pkgs.writeShellScript "router-wait-dhcp" (
        ''
          # A crash can otherwise leave a partially persisted lease row.
          # On the guest's ext4 state disk +S is inherited by new files,
          # including Kea's replacement file after lease compaction.
          set -eu
          cd /var/lib/kea
          ${pkgs.e2fsprogs.bin}/bin/chattr +S .
          if test -f dhcp4.leases; then
            ${pkgs.e2fsprogs.bin}/bin/chattr +S dhcp4.leases
          fi
        ''
        + lib.concatMapStringsSep "\n" (s: ''
          until test -n "$(${pkgs.iproute2}/bin/ip -4 -o address show dev ${s.interface} to ${s.addresses.${r.node}}/32 2>/dev/null)"; do
            (( SECONDS < 15 )) || exit 1
            ${pkgs.coreutils}/bin/sleep 0.2
          done
        '') (clients ++ lib.optional keaHa r.sync)
      );
      RestartSec = "3s";
    };
  };

  services.unbound = {
    enable = true;
    # The first matching policy wins, including PASSTHRU. Local zones are
    # answered before either policy. No runtime transfers or list downloads.
    settings.rpz = lib.mkIf filtering (
      lib.optional (r.allowedDomains != [ ]) {
        name = "allow.rpz.";
        zonefile = "${allow}";
      }
      ++ lib.optional (r.urlhausFile != null) {
        name = "urlhaus.rpz.";
        zonefile = "${urlhaus}";
      }
      ++ lib.mapAttrsToList (name: file: {
        name = "list-${name}.rpz.";
        zonefile = "${file}";
      }) r.dnsPolicyZones
    );
    # WAN probe targets can change independently of the recursive resolvers.
    settings.forward-zone = [
      {
        name = ".";
        forward-addr = map (f: "${f.address}@853#${f.tlsName}") r.dnsForwarders;
        forward-tls-upstream = true;
        forward-first = false;
      }
    ];
    settings.server = {
      module-config = lib.mkIf filtering ''"respip validator iterator"'';
      tls-cert-bundle = config.security.pki.caBundle;
      do-ip6 = false;
      ip-freebind = true;
      interface = [
        "127.0.0.1"
      ]
      ++ lib.concatMap (z: [
        z.addresses.${r.node}
        z.vip
      ]) zones;
      access-control = [ "127.0.0.1/32 allow" ] ++ map (z: "${z.subnet} allow") zones;
      local-zone =
        map (suffix: ''"${suffix}." static'') ([ r.localDomain ] ++ r.localZones)
        ++ lib.mapAttrsToList (domain: _: ''"${domain}." redirect'') r.dnsOverrides
        ++ map (domain: ''"${domain}." always_nxdomain'') (lib.unique r.blockedDomains);
      local-data = [
        (record "router" management.vip)
      ]
      ++ map (name: record name management.addresses.${name}) nodes
      ++ lib.mapAttrsToList (name: z: record name z.vip) r.zones
      # Redirect answers missing types (notably AAAA and HTTPS) with NODATA
      # instead of mixing the LAN address with public proxy metadata.
      ++ lib.mapAttrsToList (domain: addr: ''"${domain}. 300 IN A ${addr}"'') r.dnsOverrides
      ++ lib.concatMap (z: map (host: record host.hostname host.ip) z.dhcp.reservations) clients;
    };
  };
}
