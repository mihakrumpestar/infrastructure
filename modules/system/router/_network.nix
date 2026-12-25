{ config, lib, ... }:
let
  r = config.my.router;
  zones = builtins.attrValues r.zones;
  segments = zones ++ lib.optional (r.sync != null) r.sync;
  vlanSegments = builtins.filter (s: s.vlan != null) segments;
  addresses =
    s:
    let
      prefix = builtins.elemAt (lib.splitString "/" s.subnet) 1;
    in
    if s.addresses == null then
      [ "${s.vip}/${prefix}" ]
    else
      [ "${s.addresses.${r.node}}/${prefix}" ]
      ++ lib.optional (r.mode == "standalone" && s ? vip) "${s.vip}/32";
  network = interface: {
    matchConfig.Name = interface;
    linkConfig.RequiredForOnline = false;
    networkConfig = {
      DHCP = "no";
      IPv6AcceptRA = false;
      LinkLocalAddressing = "no";
      ConfigureWithoutCarrier = true;
    };
  };
  # Every mark must take precedence over every source rule. Keep room for
  # an unreachable rule after each lookup so a missing route cannot leak.
  sourceStart = lib.max 120 (110 + 2 * builtins.length r.paths);
  numbered = lib.imap0 (index: p: p // { inherit index; }) r.paths;
  rules =
    s:
    let
      pair = priority: match: [
        (
          match
          // {
            Table = s.table;
            Priority = priority;
            Family = "ipv4";
          }
        )
        (
          match
          // {
            Type = "unreachable";
            Priority = priority + 1;
            Family = "ipv4";
          }
        )
      ];
    in
    pair (110 + s.index * 2) { FirewallMark = s.table; }
    ++ pair (sourceStart + s.index * 2) { From = "${s.source}/32"; };
  wan =
    interface:
    let
      paths = builtins.filter (s: s.interface == interface) numbered;
    in
    lib.nameValuePair "10-router-${interface}" (
      network interface
      // {
        address = lib.concatMap addresses paths;
        routes = map (s: {
          Table = s.table;
          Destination = "0.0.0.0/0";
          Gateway = s.gateway;
          GatewayOnLink = true;
          PreferredSource = s.source;
        }) paths;
        routingPolicyRules = lib.concatMap rules paths;
      }
    );
  lan =
    interface:
    lib.nameValuePair "10-router-${interface}" (
      network interface
      // {
        address = lib.concatMap addresses (
          builtins.filter (s: s.vlan == null && s.interface == interface) zones
        );
        vlan = map (s: s.interface) (builtins.filter (s: s.parent == interface) vlanSegments);
      }
    );
in
{
  networking = {
    useDHCP = lib.mkForce false;
    dhcpcd.enable = lib.mkForce false;
    enableIPv6 = lib.mkForce false;
    networkmanager.enable = lib.mkForce false;
  };
  services.resolved.enable = lib.mkForce false;
  boot.kernel.sysctl = {
    # nftables enables forwarding only after successful installation.
    "net.ipv4.ip_forward" = lib.mkForce null;
    "net.ipv4.conf.all.rp_filter" = lib.mkForce 2;
    "net.ipv4.conf.default.rp_filter" = 2;
    "net.ipv4.conf.all.arp_filter" = lib.mkForce 0;
    "net.ipv4.conf.all.route_localnet" = lib.mkForce 0;
    "net.ipv4.conf.all.accept_redirects" = 0;
    "net.ipv4.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.send_redirects" = 0;
    "net.ipv4.conf.default.send_redirects" = 0;
  };

  systemd.network = {
    enable = true;
    wait-online.enable = false;
    # The controller owns exactly one main-table route; networkd owns the rest.
    config.networkConfig.ManageForeignRoutes = false;
    netdevs = builtins.listToAttrs (
      map (s: {
        name = "20-${s.interface}";
        value = {
          netdevConfig = {
            Kind = "vlan";
            Name = s.interface;
          };
          vlanConfig.Id = s.vlan;
        };
      }) vlanSegments
    );
    networks = builtins.listToAttrs (
      map wan r.wanInterfaces
      ++ map lan r.lanInterfaces
      ++ map (s: {
        name = "15-${s.interface}";
        value = network s.interface // {
          address = addresses s;
        };
      }) vlanSegments
    );
  };
}
