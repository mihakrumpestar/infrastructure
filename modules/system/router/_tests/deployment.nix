{
  pkgs,
  r,
  sshPorts,
}:
let
  inherit (pkgs) lib;
  dashboard = import ./dashboard.nix { inherit pkgs r; };
  # VDE switches correspond to physical cables, not 802.1Q tags.
  switches = builtins.listToAttrs (
    lib.imap1 (value: name: { inherit name value; }) (r.wanInterfaces ++ r.lanInterfaces)
  );
  nic = device: {
    vlan = switches.${device};
    assignIP = false;
  };
  wanDevice = device: "eth${toString switches.${device}}";
  forwarders = map (f: f.address) r.dnsForwarders;
  aliases = lib.unique (r.targets ++ forwarders);
  # Synthetic credentials, trusted only by the isolated router guest. The
  # issuer key stays in the build directory, not in the test output.
  tls = pkgs.runCommand "router-test-dns-tls" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir "$out"
    openssl req -new -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
      -subj '/CN=Router test CA' -days 3650 -addext 'basicConstraints=critical,CA:TRUE' \
      -keyout ca.key -out "$out/ca.pem"
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -out "$out/server.key"
    issue() {
      openssl req -new -key "$out/server.key" -CA "$out/ca.pem" -CAkey ca.key \
        -subj '/CN=Test resolver' -days 3650 -addext 'basicConstraints=critical,CA:FALSE' \
        -addext "subjectAltName=$2" -out "$out/$1.pem"
    }
    issue server '${lib.concatMapStringsSep "," (f: "DNS:${f.tlsName}") r.dnsForwarders}'
    issue mismatch DNS:wrong.invalid
  '';
  upstream = p: {
    address = p.gateway;
    prefixLength = lib.toInt (builtins.elemAt (lib.splitString "/" p.subnet) 1);
  };
  # Exercise a translated TCP port on a non-preferred uplink even if the
  # deployed services are all on the primary. Never shadow a real service.
  unusedPort = lib.findFirst (
    port: port <= 65535 && !(builtins.any (f: f.port == port) r.portForwards)
  ) null (lib.range 18080 (18080 + builtins.length r.portForwards));
  synthetic =
    lib.optional (builtins.length r.paths > 1 && r.portForwards != [ ] && unusedPort != null)
      {
        inherit (builtins.head r.portForwards) zone destination;
        uplink = (builtins.elemAt r.paths 1).name;
        protocol = "tcp";
        port = unusedPort;
        destinationPort = 80;
      };
  forwards = r.portForwards ++ synthetic;
  # Listen on both transports, including the unpublished one. Bind each
  # socket to the exact backend so a different host or port cannot pass.
  listener =
    f: protocol:
    let
      port = toString f.destinationPort;
      socket = if protocol == "tcp" then "TCP4-LISTEN" else "UDP4-RECVFROM";
      reply = pkgs.writeShellScript "router-test-${protocol}-reply" ''
        read -r request || exit 1
        echo "$request" >> /run/forward-requests
        echo "$SOCAT_PEERADDR ${f.destination}:${port} ${protocol}"
      '';
    in
    {
      name = "backend-${protocol}-${f.destination}-${port}";
      value.serviceConfig.ExecStart = "${pkgs.socat}/bin/socat ${socket}:${port},bind=${f.destination},reuseaddr,fork EXEC:${reply}";
    };
  clients = lib.imap1 (i: name: {
    inherit name;
    machine = "lan${toString i}";
  }) (builtins.attrNames r.zones);
  clientNode =
    { name, machine }:
    let
      z = r.zones.${name};
      tagged = z.vlan != null;
      device = if tagged then "tagged" else "eth1";
      services = builtins.filter (f: f.zone == name) forwards;
    in
    {
      name = machine;
      value = {
        virtualisation.interfaces.eth1 = nic (if tagged then z.parent else z.interface);
        networking.firewall.allowedTCPPorts = map (f: f.destinationPort) services;
        networking.firewall.allowedUDPPorts = map (f: f.destinationPort) services;
        systemd.services = builtins.listToAttrs (
          builtins.concatMap (f: [
            (listener f "tcp")
            (listener f "udp")
          ]) services
        );
        systemd.network = {
          enable = true;
          netdevs = lib.optionalAttrs tagged {
            "10-tagged" = {
              netdevConfig = {
                Kind = "vlan";
                Name = device;
              };
              vlanConfig.Id = z.vlan;
            };
          };
          networks = {
            "10-client" = {
              matchConfig.Name = device;
              DHCP = if z.dhcp == null then "no" else "ipv4";
              linkConfig.RequiredForOnline = false;
            };
          }
          // lib.optionalAttrs tagged {
            "10-trunk" = {
              matchConfig.Name = "eth1";
              vlan = [ device ];
              linkConfig.RequiredForOnline = false;
            };
          };
        };
        environment.systemPackages = [
          pkgs.netcat-openbsd
          pkgs.curl
          pkgs.dig
          pkgs.iperf3
        ];
      };
    };
  feeds =
    lib.optional (r.urlhausFile != null) "urlhaus"
    ++ map (name: "list-${name}") (builtins.attrNames r.dnsPolicyZones);
  fixture = lib.findFirst (name: !(r.dnsPolicyZones ? ${name})) null (
    map (i: "fixture${toString i}") (lib.range 1 (builtins.length feeds + 1))
  );
in
pkgs.testers.runNixOSTest {
  name = "router-deployment";
  sshBackdoor.enable = false;
  # Keep the actual site policy isolated from public networks and real LANs.
  nodeDefaults = {
    virtualisation.vlans = [ ];
    virtualisation.restrictNetwork = true;
    networking.useDHCP = false;
  };
  nodes = {
    router = {
      imports = [
        (import ./guest.nix { inherit r switches; })
      ]
      ++ lib.optional (r.dashboard != null) dashboard.guest;
      virtualisation.memorySize = 4096;
      services.openssh.ports = lib.mkForce sshPorts;
      my.router = {
        portForwards = synthetic;
        # Use deterministic names for precedence tests alongside the real RPZs.
        dnsOverrides = {
          "apps.forward.example.org" = "192.0.2.10";
          "special.apps.forward.example.org" = "192.0.2.11";
        };
        allowedDomains = [
          "safe.forward.example.org"
          "*.safe.forward.example.org"
        ];
        dnsPolicyZones.${fixture} = pkgs.writeText "dns-policy-fixture.rpz" ''
          $TTL 60
          @ SOA localhost. root.localhost. 1 60 60 3600 60
          @ NS localhost.
          ads.forward.example.org CNAME .
          track.forward.example.org CNAME .
          *.track.forward.example.org CNAME .
          safe.forward.example.org CNAME .
          *.safe.forward.example.org CNAME .
        '';
      };
      # Only the isolated ISP's synthetic records are unsigned.
      security.pki.certificateFiles = [ "${tls}/ca.pem" ];
      services.unbound.settings.server.domain-insecure = [ "forward.example.org." ];
      environment.systemPackages = [
        pkgs.jq
        pkgs.dig
      ];
    };
    isp = {
      imports = [ (import ./probe-isp.nix { inherit r tls; }) ];
      virtualisation.interfaces = builtins.listToAttrs (
        map (device: {
          name = wanDevice device;
          value = nic device;
        }) r.wanInterfaces
      );
      environment.systemPackages = [ pkgs.socat ];
      systemd.services.reflector = import ./reflector.nix pkgs 80;
      systemd.services.iperf3 = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.iperf3}/bin/iperf3 -4 -s";
      };
      networking.interfaces =
        builtins.listToAttrs (
          map (device: {
            name = wanDevice device;
            value.ipv4.addresses = map upstream (builtins.filter (p: p.interface == device) r.paths);
          }) r.wanInterfaces
        )
        // {
          lo.ipv4.addresses = map (address: {
            inherit address;
            prefixLength = 32;
          }) aliases;
        };
      networking.firewall.enable = false;
    };
  }
  // builtins.listToAttrs (map clientNode clients);
  testScript = ''
    import json
    from datetime import timedelta
    from ipaddress import ip_address, ip_interface, ip_network
    from shlex import quote

    timeout = timedelta(seconds=30)
    dns_probes = ${if r.dnsProbes then "True" else "False"}
    interval = ${toString r.probeIntervalSeconds}
    probe_timeout = ${toString r.probeTimeoutSeconds}
    failure_budget = ${toString r.failureRounds} * (interval + probe_timeout)
    if dns_probes:
        failure_budget += ${toString r.dnsProbeIntervalSeconds}
    transition_timeout = timeout + timedelta(seconds=failure_budget + ${toString r.recoverySeconds})
    paths = json.loads(r"""${builtins.toJSON r.paths}""")
    zones = json.loads(r"""${builtins.toJSON r.zones}""")
    clients = {${lib.concatMapStringsSep ", " (c: ''"${c.name}": ${c.machine}'') clients}}
    management = next(name for name, z in zones.items() if z["management"])
    admin = clients[management]
    admin_zone = zones[management]
    local_query = f"dig +short @{admin_zone['vip']} router.${r.localDomain}. | grep -Fx {admin_zone['vip']}"
    internet = next((name for name, z in zones.items() if z["internet"]), management)
    zone = zones[internet]
    client = clients[internet]
    lan = zone["parent"] or zone["interface"]
    blocked: list[str] = ${builtins.toJSON r.blockedAddresses}
    administrators: list[str] = ${builtins.toJSON r.administrators}
    ssh_ports: list[int] = ${builtins.toJSON sshPorts}
    targets: list[str] = ${builtins.toJSON r.targets}
    forwarders: list[str] = ${builtins.toJSON forwarders}
    tls_names: list[str] = ${builtins.toJSON (map (f: f.tlsName) r.dnsForwarders)}
    endpoint = next(address for address in targets if address not in blocked)
    forwards = json.loads(r"""${builtins.toJSON forwards}""")
    primary = paths[0]
    shaped = [p for p in paths if p["sqm"]]
    uploads = {p["interface"] for p in shaped}
    devices = uploads.union(${builtins.toJSON r.lanInterfaces})

    def qdiscs(device):
        return json.loads(router.succeed(f"tc -s -j qdisc show dev {device}"))

    def queues(device):
        stats = qdiscs(device)
        by_handle = {q["handle"]: q for q in stats}
        root = by_handle["1:"]
        bands = len(shaped) + 1
        assert root["kind"] == "prio" and root["root"] and root["options"]["bands"] == bands, stats
        assert root["options"]["priomap"] == [bands - 1] * 16, root
        bypass = by_handle[f"{bands:x}0:"]
        assert bypass["kind"] == "fq_codel" and bypass["parent"] == f"1:{bands:x}", stats
        counters = {None: bypass["bytes"]}
        upload = device in uploads
        for band, p in enumerate(shaped, 1):
            if upload and p["interface"] != device:
                assert f"{band:x}0:" not in by_handle, stats
                continue
            cake = by_handle[f"{band:x}0:"]
            assert cake["kind"] == "cake" and cake["parent"] == f"1:{band:x}", stats
            # tc reports bytes per second, not kbit/s.
            options = cake["options"]
            rate = p["sqm"]["uploadKbit" if upload else "downloadKbit"]
            assert options["bandwidth"] * 8 == rate * 1000, cake
            assert options["diffserv"] == "besteffort" and options["split_gso"], cake
            for field in ("overhead", "mpu"):
                assert options.get(field, 0) == p["sqm"][field], cake
            if upload:
                assert options["nat"] and options["flowmode"] == "dual-srchost", cake
            else:
                assert options["ingress"] and options["flowmode"] == "dual-dsthost", cake
            counters[p["name"]] = cake["bytes"]
        return counters

    def check_sqm():
        if not shaped:
            router.fail("systemctl is-active --quiet router-sqm.service")
            return
        router.wait_for_unit("router-sqm.service")
        for device in devices:
            queues(device)

    def check_burst(device, before, expected=None):
        after = queues(device)
        # The echo burst carries 19,200 payload bytes each way. Allow unrelated
        # health probes, but not the burst itself, through other CAKE queues.
        assert after[expected] - before[expected] >= 19200, (device, before, after)
        for name in after:
            if name is not None and name != expected:
                assert 0 <= after[name] - before[name] < 4096, (device, before, after)

    # All configured endpoints are isolated aliases on the ISP VM.
    burst = "ping -4 -n -q -c 16 -s 1200 -i 0.1 -W 1"
    sample = f"LC_ALL=C ping -4 -n -q -c 8 -i 0.2 -W 1 {endpoint}"

    def avg_ms(summary):
        return float(summary.split(" = ")[-1].split("/")[1])

    def primary_transfer(device, direction, flag):
        idle = avg_ms(client.succeed(sample))
        before = queues(device)[primary["name"]]
        loaded = avg_ms(client.succeed(
            f"timeout -k 2 15 iperf3 -4 -c {endpoint} -J -t 4 {flag} > /run/transfer.json & "
            f"pid=$!; sleep 1; {sample} && kill -0 $pid && wait $pid"
        ))
        result = json.loads(client.succeed("cat /run/transfer.json"))
        received = result["end"]["sum_received"]
        after = queues(device)[primary["name"]]
        # Compare actual delivered TCP payload with the corresponding egress
        # counter, not a throughput or latency target on a virtual CPU.
        assert after - before >= received["bytes"] > 0, (device, before, after, received)
        print(f"{primary['name']} {direction}: {received['bits_per_second'] / 1e6:.2f} Mbit/s, "
              f"mean RTT idle {idle:.3f} ms, loaded {loaded:.3f} ms, "
              f"{device} CAKE {after - before} bytes")

    def wait_for_preferred(name):
        # If a fallback wins the first probe, allow the full recovery hold.
        router.wait_until_succeeds(
            f"""jq -e 'has("preferred") and .preferred == {json.dumps(name)}' /run/router-wan/status.json""",
            timeout=transition_timeout,
        )
        if name is None:
            router.succeed('test -z "$(ip -4 route show default)"')

    request = f"curl -4fsS --max-time 3 http://{endpoint}/"

    def check_nat(p):
        if zone["internet"]:
            client.wait_until_succeeds(f"{request} | grep -Fx {p['vip']}", timeout=timeout)
        else:
            client.fail(request)

    def check_forward(address, protocol, port, backend=None):
        # Accept a reply only from the requested public endpoint. On denial
        # even a UDP reply sourced from a different address must fail the test.
        if protocol == "udp":
            peer = "UDP4-SENDTO" if backend else "UDP4-DATAGRAM"
        else:
            peer = "TCP4"
        command = (f"echo {address}:{port} | timeout 4 socat -t 2 - "
                   f"{peer}:{address}:{port},bind={endpoint}")
        if backend is None and protocol == "tcp":
            isp.fail(command)
            return
        reply = isp.succeed(command).strip()
        expected = f"{endpoint} {backend} {protocol}" if backend else ""
        assert reply == expected, (address, protocol, port, expected, reply)

    def published_forward(f, allowed=True):
        vip = next(p["vip"] for p in paths if p["name"] == f["uplink"])
        backend = f"{f['destination']}:{f['destinationPort']}"
        check_forward(vip, f["protocol"], f["port"], backend if allowed else None)

    start_all()
    router.wait_for_unit("multi-user.target")
    router.wait_for_unit("router-wan.service")
    if dns_probes:
        isp.wait_for_unit("unbound.service", timeout=timeout)
    print(router.succeed("ip -br -4 addr show"))
    for p in paths:
        source = p["source"]
        router.wait_until_succeeds(
            f"ip -4 route get {endpoint} from {source} | grep -F 'via {p['gateway']} dev {p['interface']}'",
            timeout=timeout,
        )
        if dns_probes:
            for target in targets:
                for transport in ("+notcp", "+tcp"):
                    rc, response = router.execute(
                        f"dig -r -4 -b {source} @{target} . SOA {transport} "
                        f"+time={probe_timeout} +tries=1 +noedns +ignore +noall +answer"
                    )
                    assert rc == 0 and "IN SOA" in " ".join(response.split()), (source, target, transport, response)
    for device in ${builtins.toJSON r.wanInterfaces}:
        expected_addresses = set()
        for p in paths:
            if p["interface"] == device:
                expected_addresses.add(f"{p['source']}/{ip_network(p['subnet']).prefixlen}")
                if p["addresses"] is not None:
                    expected_addresses.add(f"{p['vip']}/32")
        for address in expected_addresses:
            router.wait_until_succeeds(f"ip -4 -o addr show dev {device} | grep -F ' {address} '", timeout=timeout)
        addresses = router.succeed(f"ip -4 -o address show dev {device} scope global").splitlines()
        assert {line.split()[3] for line in addresses} == expected_addresses, addresses
    wait_for_preferred(primary["name"])
    if "${r.inspection}" != "off":
        router.wait_for_unit("suricata.service")
        router.wait_until_succeeds("grep -Eq '^[[:space:]]*0[[:space:]]' /proc/net/netfilter/nfnetlink_queue")
        with subtest("running Suricata uses the configured queue, drop SIDs and stream mode"):
            pid = int(router.succeed("systemctl show -p MainPID --value suricata.service"))
            argv = router.succeed(rf"tr '\0' '\n' < /proc/{pid}/cmdline").splitlines()
            for flag in ("-q", "-S", "-c"):
                assert argv.count(flag) == 1, flag
            assert argv[argv.index("-q") + 1] == "0"
            rules_file = quote(argv[argv.index("-S") + 1])
            settings_file = quote(argv[argv.index("-c") + 1])
            drop_sids = router.succeed(r"""awk '$1 == "drop" {
                if (!match(tolower($0), /[(;]\s*sid\s*:\s*([0-9]+)\s*;/, sid)) exit 1
                print sid[1]
            } END { if (!NR) exit 1 }' """ + rules_file)
            approved_sids: list[int] = ${builtins.toJSON r.inspectSids}
            assert set(map(int, drop_sids.split())) == set(approved_sids)
            inline = router.succeed("sed -n '/^stream:$/,/^[^ ]/s/^  inline: //p' " + settings_file)
            assert inline.strip() == "${if r.inspection == "block" then "yes" else "no"}"
    else:
        router.fail("systemctl is-active --quiet suricata.service")
    router.fail("systemctl is-active --quiet keepalived conntrackd")
    if 9100 not in ssh_ports:
        assert not router.succeed("ss -H -ltn 'sport = :9100'").strip()

    lease_checks: list[str] = []
    for name, machine in clients.items():
        z = zones[name]
        device = "tagged" if z["vlan"] is not None else "eth1"
        subnet = ip_network(z["subnet"])
        dhcp = z["dhcp"]
        gateway = z["vip"]
        machine.wait_until_succeeds(f"ip link show dev {device} | grep -w LOWER_UP", timeout=timeout)
        if dhcp:
            machine.wait_until_succeeds(f"ip -4 route show default | grep -F 'via {gateway} dev {device}'")
            dns_server = dhcp["dnsServer"] or gateway
            machine.wait_until_succeeds(
                f"networkctl --no-pager status {device} | awk '$1 == \"DNS:\" {{print $2}}' | grep -Fx {dns_server}",
                timeout=timeout,
            )
            lease = ip_interface(machine.succeed(f"ip -4 -o address show dev {device} scope global").split()[3])
            assert lease.network == subnet, lease
            assert ip_address(dhcp["start"]) <= lease.ip <= ip_address(dhcp["end"]), lease
            address = str(lease.ip)
            mac = machine.succeed(f"cat /sys/class/net/{device}/address").strip()
            lease_checks.append(f"grep -F '{address},{mac},' /var/lib/kea/dhcp4.leases | cut -d, -f4 | "
                                f"grep -Fx {dhcp['leaseSeconds']}")
        else:
            reserved = {gateway, *z["addresses"].values(), *blocked}
            address = next(str(ip) for ip in subnet.hosts() if str(ip) not in reserved)
            machine.succeed(f"ip addr add {address}/{subnet.prefixlen} dev {device}",
                            f"ip route add default via {gateway} dev {device}")
        aliases = {f["destination"] for f in forwards if f["zone"] == name}
        if z["management"] and administrators:
            aliases.add(administrators[0])
        for alias in aliases - {address}:
            machine.succeed(f"ip addr add {alias}/32 dev {device}")
        machine.succeed(f"ping -4 -n -c1 -W2 {gateway}")

    # Full threat and content zones load before Unbound signals readiness.
    router.wait_for_unit("unbound.service", timeout=timedelta(seconds=90))
    admin.succeed(local_query)
    node_address = admin_zone["addresses"]["${r.node}"]
    admin.succeed(f"dig +short @{admin_zone['vip']} ${r.node}.${r.localDomain}. | grep -Fx {node_address}")
    local_zones: list[str] = ${builtins.toJSON r.localZones}
    for suffix in local_zones:
        admin.succeed(f"dig @{admin_zone['vip']} missing-router-test.{suffix}. A | grep -F 'status: NXDOMAIN'")
    admin_bind = f"-s {administrators[0]}" if administrators else ""
    ssh_checks = [f"nc -zw 3 {admin_bind} {node_address} {port}" for port in ssh_ports]
    for ssh in ssh_checks:
        admin.wait_until_succeeds(ssh, timeout=timeout)
    if 9100 not in ssh_ports:
        admin.fail(f"nc -zw 2 {admin_bind} {node_address} 9100")

    ${lib.optionalString (r.dashboard != null) dashboard.script}

    with subtest("published endpoints preserve the source, backend and translated port"):
        backends = {(f["zone"], f["destination"], f["destinationPort"]) for f in forwards}
        for name, target, port in backends:
            machine = clients[name]
            for protocol, flag in [("tcp", "t"), ("udp", "u")]:
                machine.succeed(f"systemctl start backend-{protocol}-{target}-{port}.service")
                machine.wait_until_succeeds(f"ss -H -ln{flag} | grep -F ' {target}:{port} '", timeout=timeout)
        wait_for_preferred(primary["name"])
        for f in forwards:
            published_forward(f)

    with subtest("unpublished protocols, uplinks, ports and direct backend access are denied"):
        published = {(f["uplink"], f["protocol"], f["port"]) for f in forwards}
        denied = set()
        for machine in clients.values():
            machine.succeed(": > /run/forward-requests")
        for f in forwards:
            for p in paths:
                if (p["name"], f["protocol"], f["port"]) not in published:
                    denied.add((p["vip"], f["protocol"], f["port"]))
                if p["name"] != f["uplink"]:
                    continue
                other = "udp" if f["protocol"] == "tcp" else "tcp"
                if (p["name"], other, f["port"]) not in published:
                    denied.add((p["vip"], other, f["port"]))
                for port in (f["destinationPort"], 80, f["port"] % 65535 + 1):
                    if (p["name"], f["protocol"], port) not in published:
                        denied.add((p["vip"], f["protocol"], port))
                        break
                isp.succeed(f"ip route replace {f['destination']}/32 via {p['vip']}")
                check_forward(f["destination"], f["protocol"], f["destinationPort"])
        for address, protocol, port in sorted(denied):
            check_forward(address, protocol, port)
        # A dropped return packet is not proof that ingress was rejected.
        for machine in clients.values():
            machine.succeed("test ! -s /run/forward-requests")
    with subtest("split DNS suppresses public service hints and applies the closest override"):
        query = f"dig -r +tries=1 +time=3 @{zone['vip']}"
        for transport in ("+tcp", "+notcp"):
            for label, address in [("apps", "192.0.2.10"), ("web.apps", "192.0.2.10"),
                                   ("special.apps", "192.0.2.11")]:
                name = f"{label}.forward.example.org."
                assert client.succeed(f"{query} {transport} +short {name} A").strip() == address
                for kind in ("AAAA", "HTTPS", "SVCB"):
                    answer = client.succeed(f"{query} {transport} {name} {kind}")
                    assert "status: NOERROR" in answer and "ANSWER: 0," in answer, answer

    with subtest("pinned DNS policies block names while allowing explicit exceptions"):
        for label in ("ads", "track", "img.track"):
            answer = client.succeed(f"{query} {label}.forward.example.org. A")
            assert "status: NXDOMAIN" in answer, answer
        for label in ("safe", "img.safe"):
            answer = client.succeed(f"{query} +short {label}.forward.example.org. A")
            assert answer.strip() == "192.0.2.53", answer

    with subtest("sample each deployed feed's exact and wildcard NXDOMAIN rules"):
        # The isolated ISP refuses unknown names, so a missed block cannot
        # accidentally pass as an upstream NXDOMAIN.
        policy_files = router.succeed(
            "awk '/^rpz:/{rpz=1} rpz && / name:/{name=$2} rpz && / zonefile:/{print name,$2;rpz=0}' "
            "/etc/unbound/unbound.conf"
        )
        files = dict(line.split() for line in policy_files.splitlines())
        feeds: list[str] = ${builtins.toJSON feeds}
        # Sample in the guest; the full feeds can be very large. Only test
        # children covered by a wildcard, and respect earlier PASSTHRU rules.
        sample_rules = r"""awk '
          function allowed(q) {
            if (q in allow) return 1
            while (sub(/^[^.]+[.]/, "", q))
              if (("*." q) in allow) return 1
            return 0
          }
          NR == FNR { if ($3 == "rpz-passthru.") allow[tolower($1)] = 1; next }
          { sub(/;.*/, "") }
          NF >= 3 && toupper($(NF-1)) == "CNAME" && $NF == "." {
            q = tolower($1)
            wildcard = sub(/^[*][.]/, "child.", q)
            if (q !~ /^[a-z0-9_-]+([.][a-z0-9_-]+)*$/ || length(q) > 253 || allowed(q)) next
            if (!found[wildcard]++) print q
            if (found[0] && found[1]) exit
          }'"""
        for feed in feeds:
            path = files[f"{feed}.rpz."]
            samples = router.succeed(f"{sample_rules} {files['allow.rpz.']} {path}").splitlines()
            if not samples:
                print(f"{feed}: no unexcepted NXDOMAIN rules to sample")
            for name in samples:
                assert name and all(c.isalnum() or c in ".-_" for c in name), feed
                answer = client.succeed(f"{query} {name}. A")
                assert "status: NXDOMAIN" in answer, (feed, name, answer)
        print(router.succeed("grep -E 'MemTotal|MemAvailable|SwapTotal' /proc/meminfo; "
                             "systemctl show unbound -p MemoryCurrent -p MemoryPeak"))

    with subtest("LAN DNS works through each authenticated TLS forwarder alone"):
        isp.wait_for_unit("unbound.service", timeout=timeout)
        configured = router.succeed("awk '$1 == \"forward-addr:\" {print $2}' /etc/unbound/unbound.conf")
        expected = [f"{ip}@853#{name}" for ip, name in zip(forwarders, tls_names, strict=True)]
        assert sorted(configured.split()) == sorted(expected), configured
        # Count only Unbound's outbound DNS, not the WAN monitor's root SOA probes.
        router.succeed("nft add table inet dns_test",
                       "nft 'add chain inet dns_test output { type filter hook output priority -10; }'",
                       "nft 'add rule inet dns_test output meta skuid unbound meta l4proto { tcp, udp } "
                       "th dport 53 counter'")
        isp.succeed("nft add table inet forwarders",
                    "nft 'add chain inet forwarders input { type filter hook input priority -10; }'")
        # A fresh name on each pass prevents a cached reply from passing the test.
        for i, resolver in enumerate(forwarders, 1):
            isp.succeed("nft flush chain inet forwarders input")
            for offline in forwarders:
                if offline != resolver:
                    isp.succeed(f"nft 'add rule inet forwarders input ip daddr {offline} "
                                "tcp dport 853 reject with tcp reset'")
            isp.succeed(f"nft add rule inet forwarders input ip daddr {resolver} tcp dport 853 counter")
            client.wait_until_succeeds(
                f"{query} +short resolver{i}.forward.example.org. A | grep -Fx 192.0.2.53",
                timeout=timeout,
            )
            isp.succeed("nft list chain inet forwarders input | grep -E 'counter packets [1-9]'")
        isp.succeed("nft delete table inet forwarders")
    with subtest("a trusted certificate for the wrong name fails closed without plaintext DNS"):
        # Restart to close existing TLS connections. The same records remain
        # available on port 53, so a plaintext fallback would still resolve.
        isp.succeed("ln -sfn ${tls}/mismatch.pem /var/lib/unbound/server.pem", "systemctl restart unbound")
        name = "mismatch.forward.example.org."
        router.succeed(f"dig +short @{forwarders[0]} {name} A | grep -Fx 192.0.2.53")
        answer = client.succeed(f"dig +tries=1 +time=20 @{zone['vip']} {name} A")
        assert "status: SERVFAIL" in answer, answer
        router.succeed("nft list chain inet dns_test output | grep -F 'counter packets 0 bytes 0'",
                       "nft delete table inet dns_test")
        isp.succeed("ln -sfn ${tls}/server.pem /var/lib/unbound/server.pem", "systemctl restart unbound")
    check_sqm()
    if shaped:
        with subtest("stopping and starting SQM removes and restores all queue trees"):
            router.succeed("systemctl stop router-sqm.service")
            for device in devices:
                remaining = qdiscs(device)
                assert not any(q["kind"] == "cake" or q["handle"] == "1:" for q in remaining), remaining
            router.succeed("systemctl start router-sqm.service")
            check_sqm()

        with subtest("router-originated uploads are shaped per path, local LAN replies are not"):
            for p in shaped:
                device = p["interface"]
                before_tx = queues(device)
                router.succeed(f"{burst} -I {p['source']} {endpoint}")
                check_burst(device, before_tx, p["name"])
            before_lan = queues(lan)
            client.succeed(f"{burst} {zone['vip']}")
            check_burst(lan, before_lan)

    if primary["sqm"] and zone["internet"]:
        with subtest("approved primary transfers use CAKE in both directions under load"):
            isp.wait_for_unit("iperf3.service")
            primary_transfer(primary["interface"], "upload", "")
            primary_transfer(lan, "download", "-R")

    with subtest("path-specific probe sources and NAT addresses never fall back to another route"):
        isp.wait_for_unit("reflector.service")
        wait_for_preferred(primary["name"])
        for i, p in enumerate(paths):
            check_nat(p)
            if shaped and zone["internet"]:
                # Unshaped paths must use the bypass wherever they share a queue tree.
                active = devices.intersection({lan, p["interface"]})
                before = {device: queues(device) for device in active}
                client.succeed(f"{burst} {endpoint}")
                for device in active:
                    check_burst(device, before[device], p["name"] if p["sqm"] else None)
            router.succeed(f"ip -4 route del table {p['table']} default")
            lookup = f"ip -4 route get {endpoint} from {p['source']}"
            router.fail(lookup)
            next_path = paths[i + 1]["name"] if i + 1 < len(paths) else None
            wait_for_preferred(next_path)
            ${lib.optionalString (r.dashboard != null) "check_dashboard_path(next_path)"}
            router.fail(lookup)
            # All gateways live on the ISP VM, so a leaked fallback reply would succeed.
            for f in forwards:
                if f["uplink"] == p["name"]:
                    published_forward(f, allowed=False)
        client.fail(request)

    with subtest("standalone lease and SSH host identity survive sudden power loss"):
        fingerprint = "ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
        host_id = router.succeed(fingerprint).split()[1]
        for row in lease_checks:
            router.succeed(row)
        router.crash()
        router.start()
        if lease_checks:
            router.wait_for_unit("kea-dhcp4-server.service")
            for row in lease_checks:
                router.succeed(row)
            router.wait_until_succeeds(
                f"journalctl -b -u kea-dhcp4-server.service | grep -F 'saw {len(lease_checks)} leases'", timeout=timeout
            )
            router.fail("journalctl -b -u kea-dhcp4-server.service | grep -F LEASE_LOAD_ROW_ERROR")
        else:
            router.fail("systemctl is-active --quiet kea-dhcp4-server.service")
        router.wait_for_unit("sshd.service")
        assert router.succeed(fingerprint).split()[1] == host_id, "SSH host fingerprint changed"
        for ssh in ssh_checks:
            admin.wait_until_succeeds(ssh, timeout=timeout)
        # Kea and SSH can be up before the RPZs finish loading on this boot.
        router.wait_for_unit("unbound.service", timeout=timedelta(seconds=90))
        wait_for_preferred(primary["name"])
        check_nat(primary)
        for f in forwards:
            published_forward(f)
        check_sqm()
  ''
  + (import ./probe-failure.nix { inherit r; });
}
