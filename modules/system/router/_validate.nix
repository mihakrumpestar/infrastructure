{ lib, r }:
let
  ha = r.mode == "ha";
  zones = builtins.attrValues r.zones;
  segments = zones ++ lib.optional (r.sync != null) r.sync;
  networks = segments ++ r.paths;
  tagged = builtins.filter (s: s.vlan != null) segments;
  devices = r.wanInterfaces ++ r.lanInterfaces;
  macs = builtins.attrValues r.macAddresses;
  clients = builtins.filter (z: z.dhcp != null) zones;
  nodes =
    if r.ha == null then
      [ r.node ]
    else
      [
        r.ha.primary
        r.ha.standby
      ];
  unique = xs: builtins.length xs == builtins.length (lib.unique xs);
  number = ip: builtins.foldl' (n: x: 256 * n + lib.toInt x) 0 (lib.splitString "." ip);
  range =
    s:
    let
      pair = lib.splitString "/" s.subnet;
      base = number (builtins.head pair);
      bits = 32 - lib.toInt (builtins.elemAt pair 1);
      size = builtins.foldl' (v: _: v * 2) 1 (lib.range 1 bits);
    in
    {
      inherit base size;
      top = base + size - 1;
    };
  contains =
    s: addr:
    let
      b = range s;
    in
    number addr > b.base && number addr < b.top;
  disjoint = a: b: (range a).top < (range b).base || (range b).top < (range a).base;
  fixed =
    s:
    (if s.addresses == null then [ ] else builtins.attrValues s.addresses)
    ++ lib.optional (s ? vip) s.vip
    ++ lib.optional (s ? gateway) s.gateway;
  outsidePool = d: addr: d == null || number addr < number d.start || number addr > number d.end;
  validNetwork =
    s:
    let
      b = range s;
    in
    b.base == (builtins.div b.base b.size) * b.size
    && b.base >= number "1.0.0.0"
    && b.top < number "224.0.0.0"
    && (b.top < number "127.0.0.0" || b.base >= number "128.0.0.0")
    && unique (fixed s)
    && builtins.all (contains s) (fixed s)
    && builtins.length (builtins.filter (other: !disjoint s other) networks) == 1;
  validPool =
    z:
    let
      d = z.dhcp;
      reserved = map (x: x.ip) d.reservations;
    in
    d == null
    || (
      builtins.all (contains z) (
        [
          d.start
          d.end
        ]
        ++ reserved
      )
      && number d.start <= number d.end
      && unique (fixed z ++ reserved)
      && unique (map (x: x.mac) d.reservations)
      && builtins.all (outsidePool d) (fixed z ++ reserved)
    );
  validForward =
    f:
    let
      z = r.zones.${f.zone};
    in
    r.zones ? ${f.zone}
    && z.internet
    && contains z f.destination
    && !(builtins.elem f.destination (fixed z ++ r.blockedAddresses))
    && outsidePool z.dhcp f.destination;
  management = builtins.filter (z: z.management) zones;
  adminZone = builtins.head management;
  check = assertion: message: {
    inherit assertion;
    message = "router: ${message}";
  };
in
[
  (check (
    ha == (r.sync != null) && ha == (r.ha != null)
  ) "only HA requires a node pair and dedicated tagged sync segment.")
  (check (
    unique nodes
    && builtins.elem r.node nodes
    && (r.ha == null || r.ha.primaryPriority > r.ha.standbyPriority)
  ) "select distinct HA nodes and a higher priority for the primary.")
  (check (builtins.all (
    s: s.addresses == null || builtins.all (node: s.addresses ? ${node}) nodes
  ) networks) "each addressed network needs an address for every active node.")
  (check (
    !ha || builtins.all (w: w.addresses != null) r.paths
  ) "paired routers need their own probe addresses in addition to each shared WAN address.")
  (check (r.paths != [ ]) "configure at least one uplink.")
  (check (builtins.all (
    p: p.name != "none" && builtins.match "[a-z][a-z0-9_-]{0,30}" p.name != null
  ) r.paths) "use short lowercase uplink names beginning with a letter; 'none' is reserved.")
  (check (unique (
    map (p: p.table) r.paths
  )) "each uplink needs a distinct routing table and connection mark.")
  (check (unique (map (p: p.priority) r.paths)) "each uplink needs a distinct priority.")
  (check
    (
      builtins.length management == 1
      && builtins.all (
        ip: contains adminZone ip && !builtins.elem ip (fixed adminZone ++ r.blockedAddresses)
      ) r.administrators
    )
    "select one management zone; administrators must be unblocked clients there, not a router or VIP."
  )
  (check (builtins.all (n: builtins.match "[a-z][a-z0-9-]{0,30}" n != null) (
    builtins.attrNames r.zones
  )) "zone names must be short lowercase DNS labels.")
  (check
    (
      builtins.all (s: (s.parent == null) == (s.vlan == null)) segments
      && unique ([ "lo" ] ++ devices ++ map (s: s.interface) tagged)
      && unique (map (s: "${s.parent}/${toString s.vlan}") tagged)
      && unique (map (s: s.interface) segments)
    )
    "separate WAN and LAN interfaces; use one untagged zone and unique VLAN IDs per parent. Tagged segments require a parent."
  )
  (check (
    unique macs
    && !(builtins.elem "00:00:00:00:00:00" macs)
    && builtins.all (i: builtins.elem i devices) (builtins.attrNames r.macAddresses)
  ) "assign distinct, nonzero MAC addresses only to configured physical interfaces.")
  (check (unique (map (z: z.dhcp.subnetId) clients)) "DHCP subnet IDs must be unique.")
  (check (
    r.dnsForwarders != [ ] && unique (map (f: f.address) r.dnsForwarders)
  ) "configure at least one DNS-over-TLS forwarder with a distinct IPv4 address per resolver.")
  (check (unique (
    [ r.localDomain ]
    ++ r.localZones
    ++ builtins.attrNames r.dnsOverrides
    ++ lib.unique r.blockedDomains
  )) "local DNS zones, overrides and blocks must not conflict.")
  (check (builtins.all validNetwork networks) "use non-overlapping, aligned IPv4 networks with distinct usable node, VIP and gateway addresses.")
  (check (builtins.all validPool zones) "DHCP ranges must be ordered, in-subnet and exclude both nodes, VIP and unique reservations.")
  (check (!ha || r.portForwards == [ ]) "port forwarding requires standalone mode.")
  (check (unique (
    map (f: "${f.uplink}/${f.protocol}/${toString f.port}") r.portForwards
  )) "each uplink, protocol and public port combination can have only one forward.")
  (check (builtins.all validForward r.portForwards) "port forwards require an unblocked host outside the DHCP pool in the specified Internet-enabled zone.")
  (check (
    builtins.length r.targets >= 2
    && builtins.length r.targets <= 8
    && unique r.targets
    && builtins.all (ip: builtins.all (s: !(contains s ip)) networks) r.targets
  ) "use two to eight distinct off-link health targets.")
  (check (builtins.all
    (
      p:
      r.zones ? ${p.from} && r.zones ? ${p.to} && p.from != p.to && contains r.zones.${p.to} p.destination
    )
    r.permits
  ) "inter-zone permits must reference different zones and an address in the destination zone.")
]
