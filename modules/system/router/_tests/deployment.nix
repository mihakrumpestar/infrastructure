{ pkgs, r }:
let
  zone = r.zones.home;
  dnsServer = if zone.dhcp.dnsServer == null then zone.vip else zone.dhcp.dnsServer;
  primary = builtins.head r.paths;
  primary443 = builtins.filter (
    f: f.uplink == primary.name && f.zone == "home" && f.port == 443 && f.destinationPort == 443
  ) r.portForwards;
  targets = builtins.listToAttrs (
    map (f: {
      name = f.protocol;
      value = f.destination;
    }) primary443
  );
  published = map (f: "${f.uplink}/${f.protocol}/${toString f.port}") r.portForwards;
  testTarget = targets.tcp or (targets.udp or null);
  testTranslation =
    builtins.length r.paths > 1
    && testTarget != null
    && !(builtins.any (f: f.port == 18080) r.portForwards);
  upstream = p: {
    address = p.gateway;
    prefixLength = pkgs.lib.toInt (builtins.elemAt (pkgs.lib.splitString "/" p.subnet) 1);
  };
  udpResponse = pkgs.writeShellScript "router-test-udp-response" ''
    read -r destination || exit 1
    echo "$destination" >> /run/udp-forwards
    echo "$SOCAT_PEERADDR"
  '';
  # Start after adding the target alias so replies use it, not the DHCP address.
  udpReflector =
    port: target:
    pkgs.lib.mkIf (target != null) {
      serviceConfig.ExecStart = "${pkgs.socat}/bin/socat UDP4-RECVFROM:${toString port},bind=${target},fork EXEC:${udpResponse}";
    };
in
pkgs.testers.runNixOSTest {
  name = "router-deployment";
  sshBackdoor.enable = false;
  # Exercise the actual site prefix, pool, default probes and inspection
  # policy without needing real VM MACs or exposing a DHCP server to the LAN.
  nodeDefaults = {
    virtualisation.vlans = [ ];
    virtualisation.restrictNetwork = true;
    networking.useDHCP = false;
  };
  nodes = {
    router = {
      imports = [ (import ./guest.nix r) ];
      virtualisation.memorySize = 4096;
      my.router = {
        # Only the isolated guest adds a translated, TCP-only secondary forward.
        portForwards = pkgs.lib.optional testTranslation {
          uplink = (builtins.elemAt r.paths 1).name;
          protocol = "tcp";
          port = 18080;
          destination = testTarget;
          destinationPort = 80;
        };
        # Use deterministic names for precedence tests alongside the real RPZs.
        dnsOverrides = {
          "apps.forward.example.org" = "192.0.2.10";
          "special.apps.forward.example.org" = "192.0.2.11";
        };
        allowedDomains = [
          "safe.forward.example.org"
          "*.safe.forward.example.org"
        ];
        dnsPolicyZones.fixture = pkgs.writeText "dns-policy-fixture.rpz" ''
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
      services.unbound.settings.server.domain-insecure = [ "forward.example.org." ];
      environment.systemPackages = [
        pkgs.jq
        pkgs.dig
      ];
    };
    isp = {
      imports = [ ./probe-isp.nix ];
      virtualisation.interfaces.eth1.vlan = 1;
      environment.systemPackages = [
        pkgs.curl
        pkgs.socat
      ];
      systemd.services.reflector = import ./reflector.nix pkgs 80;
      systemd.services.iperf3 = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.iperf3}/bin/iperf3 -4 -s";
      };
      networking.interfaces.eth1.ipv4.addresses =
        map upstream r.paths
        ++ map (address: {
          inherit address;
          prefixLength = 32;
        }) r.targets;
      networking.firewall.enable = false;
    };
    client = {
      virtualisation.interfaces.eth1.vlan = 2;
      networking.firewall.allowedTCPPorts = [
        80
        443
      ];
      networking.firewall.allowedUDPPorts = [
        80
        443
      ];
      systemd.services.reflector = import ./reflector.nix pkgs 443;
      systemd.services.http = import ./reflector.nix pkgs 80;
      systemd.services.udp-reflector = udpReflector 443 (targets.udp or null);
      systemd.services.udp-http = udpReflector 80 testTarget;
      systemd.network = {
        enable = true;
        networks."10-home" = {
          matchConfig.Name = "eth1";
          DHCP = "ipv4";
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
  testScript = ''
    import json
    from datetime import timedelta
    from ipaddress import ip_address, ip_interface, ip_network

    timeout = timedelta(seconds=30)
    dns_probes = ${if r.dnsProbes or false then "True" else "False"}
    paths = json.loads(r"""${builtins.toJSON r.paths}""")
    primary = paths[0]
    shaped = [p for p in paths if p["sqm"]]
    devices = ("${r.wan}", "${r.lan}")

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
        upload = device == "${r.wan}"
        for band, p in enumerate(shaped, 1):
            cake = by_handle[f"{band:x}0:"]
            assert cake["kind"] == "cake" and cake["parent"] == f"1:{band:x}", stats
            # tc reports bytes per second, not kbit/s.
            options = cake["options"]
            rate = p["sqm"]["uploadKbit" if upload else "downloadKbit"]
            assert options["bandwidth"] * 8 == rate * 1000, cake
            assert options["diffserv"] == "besteffort" and options["split_gso"], cake
            assert (options["overhead"], options["mpu"]) == (44, 84), cake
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

    # 1.1.1.1 is an isolated alias on the ISP VM, never the public host.
    burst = "ping -4 -n -q -c 16 -s 1200 -i 0.1 -W 1"
    sample = "LC_ALL=C ping -4 -n -q -c 8 -i 0.2 -W 1 1.1.1.1"

    def avg_ms(summary):
        return float(summary.split(" = ")[-1].split("/")[1])

    def primary_transfer(device, direction, flag):
        idle = avg_ms(client.succeed(sample))
        before = queues(device)[primary["name"]]
        loaded = avg_ms(client.succeed(
            f"timeout -k 2 15 iperf3 -4 -c 1.1.1.1 -J -t 4 {flag} > /run/transfer.json & "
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
            timeout=timeout + timedelta(seconds=${toString r.recoverySeconds}),
        )
        if name is None:
            router.succeed('test -z "$(ip -4 route show default)"')

    def check_udp_forward(address, port=443, *, allowed):
        # Require the expected peer on success, but catch replies from any address on denial.
        peer = "UDP4-SENDTO" if allowed else "UDP4-DATAGRAM"
        reply = isp.succeed(f"echo {address} | socat -t 2 - {peer}:{address}:{port},bind=1.1.1.1")
        assert reply.strip() == ("1.1.1.1" if allowed else ""), (address, port, reply)

    start_all()
    router.wait_for_unit("multi-user.target")
    router.wait_for_unit("router-wan.service")
    if dns_probes:
        isp.wait_for_unit("unbound.service", timeout=timeout)
    print(router.succeed("ip -br -4 addr show"))
    expected_addresses = set()
    for p in paths:
        source = p["source"]
        address = f"{p['vip']}/{ip_network(p['subnet']).prefixlen}"
        expected_addresses.add(address)
        router.wait_until_succeeds(
            f"ip -4 -o addr show dev ${r.wan} | grep -F ' {address} '", timeout=timeout
        )
        router.wait_until_succeeds(
            f"ip -4 route get 1.1.1.1 from {source} | grep -F 'via {p['gateway']} dev ${r.wan}'",
            timeout=timeout,
        )
        if dns_probes:
            for transport in ("+notcp", "+tcp"):
                rc, response = router.execute(
                    f"dig -r -4 -b {source} @1.1.1.1 . SOA {transport} "
                    "+time=1 +tries=1 +noedns +ignore +noall +answer"
                )
                assert rc == 0 and "IN SOA" in " ".join(response.split()), (source, transport, response)
    addresses = router.succeed("ip -4 -o address show dev ${r.wan} scope global").splitlines()
    assert {line.split()[3] for line in addresses} == expected_addresses, addresses
    wait_for_preferred(primary["name"])
    router.wait_for_unit("suricata.service")
    router.wait_until_succeeds("grep -Eq '^[[:space:]]*0[[:space:]]' /proc/net/netfilter/nfnetlink_queue")
    router.fail("systemctl is-active --quiet keepalived conntrackd")
    assert not router.succeed("ss -H -ltn 'sport = :9100'").strip()
    client.wait_until_succeeds("ip -4 route show default | grep -F 'via ${zone.vip} dev eth1'")
    client.wait_until_succeeds(
        "networkctl --no-pager status eth1 | awk '$1 == \"DNS:\" {print $2}' | grep -Fx ${dnsServer}",
        timeout=timeout,
    )
    lease = ip_interface(client.succeed("ip -4 -o address show dev eth1 scope global").split()[3])
    assert lease.network == ip_network("${zone.subnet}"), lease
    assert ip_address("${zone.dhcp.start}") <= lease.ip <= ip_address("${zone.dhcp.end}"), lease
    # Full threat and content zones load before Unbound signals readiness.
    router.wait_for_unit("unbound.service", timeout=timedelta(seconds=90))
    client.succeed(
        "dig +short @${zone.vip} router.home.arpa | grep -Fx ${zone.vip}",
        "nc -zw 3 ${zone.addresses.router-01} 22222",
    )
    client.fail("nc -zw 2 ${zone.addresses.router-01} 9100")
    targets: dict[str, str] = ${builtins.toJSON targets}
    published: list[str] = ${builtins.toJSON published}
    if targets:
        client.wait_for_unit("http.service")
    for target in set(targets.values()):
        client.succeed(f"ip addr add {target}/32 dev eth1")
        isp.succeed(f"ip route add {target}/32 via {primary['vip']}")
    outside = "curl -4fsS --interface 1.1.1.1 --max-time 3"
    forward = f"{outside} http://{primary['vip']}:443/"
    if "tcp" in targets:
        with subtest("primary TCP 443 reaches the server with the original client address"):
            client.wait_for_unit("reflector.service")
            # Plain HTTP on 443 isolates forwarding from certificate handling.
            assert isp.succeed(forward).strip() == "1.1.1.1"
            for p in paths[1:]:
                if f"{p['name']}/tcp/443" not in published:
                    isp.fail(f"{outside} http://{p['vip']}:443/")
            if f"{primary['name']}/tcp/80" not in published:
                isp.fail(f"{outside} http://{primary['vip']}:80/")
            isp.fail(f"{outside} http://{targets['tcp']}:443/")
    if "udp" in targets:
        with subtest("primary UDP 443 reaches the server with the original client address"):
            client.succeed("systemctl start udp-reflector.service")
            client.wait_until_succeeds("ss -H -lun 'sport = :443' | grep -q .", timeout=timeout)
            check_udp_forward(primary["vip"], allowed=True)
            for p in paths[1:]:
                if f"{p['name']}/udp/443" not in published:
                    check_udp_forward(p["vip"], allowed=False)
            check_udp_forward(targets["udp"], allowed=False)
            # A blocked return path alone must not count as rejecting ingress.
            assert client.succeed("cat /run/udp-forwards").splitlines() == [primary["vip"]]
    if ${if testTranslation then "True" else "False"}:
        with subtest("only secondary TCP 18080 reaches port 80 while the primary is preferred"):
            secondary = paths[1]
            client.succeed(": > /run/udp-forwards", "systemctl start udp-http.service")
            client.wait_until_succeeds("ss -H -lun 'sport = :80' | grep -q .", timeout=timeout)
            wait_for_preferred(primary["name"])
            assert isp.succeed(f"{outside} http://{secondary['vip']}:18080/secondary").strip() == "1.1.1.1"
            client.wait_until_succeeds(
                "journalctl -u http.service -o cat --no-pager | grep -F 'GET /secondary '", timeout=timeout
            )
            for p in paths:
                if p != secondary:
                    isp.fail(f"{outside} http://{p['vip']}:18080/")
            check_udp_forward(secondary["vip"], 18080, allowed=False)
            client.succeed("test ! -s /run/udp-forwards")
    with subtest("split DNS suppresses public service hints and applies the closest override"):
        query = "dig -r +tries=1 +time=3 @${zone.vip}"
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

    with subtest("each deployed feed blocks both the listed name and its children"):
        # The isolated ISP refuses unknown names, so a missed block cannot
        # accidentally pass as an upstream NXDOMAIN.
        zones = router.succeed(
            "awk '/^rpz:/{rpz=1} rpz && / name:/{name=$2} rpz && / zonefile:/{print name,$2;rpz=0}' "
            "/etc/unbound/unbound.conf"
        )
        files = dict(line.split() for line in zones.splitlines())
        for zone in ("urlhaus", "list-pro", "list-tif-1", "list-tif-2", "list-gambling", "list-nsfw"):
            path = files[f"{zone}.rpz."]
            name = router.succeed(
                f"awk '$1 ~ /^[a-z]/ && $2 == \"CNAME\" && $3 == \".\" {{print $1; exit}}' {path}"
            ).strip()
            assert name and all(c.isalnum() or c in ".-_" for c in name), zone
            for prefix in ("", "child."):
                answer = client.succeed(f"{query} {prefix}{name}. A")
                assert "status: NXDOMAIN" in answer, zone
        print(router.succeed("grep -E 'MemTotal|MemAvailable|SwapTotal' /proc/meminfo; "
                             "systemctl show unbound -p MemoryCurrent -p MemoryPeak"))

    with subtest("LAN DNS works through either forwarder alone"):
        isp.wait_for_unit("unbound.service", timeout=timeout)
        isp.succeed("nft add table inet forwarders",
                    "nft 'add chain inet forwarders input { type filter hook input priority -10; }'")
        # A fresh name on each pass prevents a cached reply from passing the test.
        for label, offline in [("one", "9.9.9.9"), ("two", "1.1.1.1")]:
            isp.succeed("nft flush chain inet forwarders input",
                        f"nft 'add rule inet forwarders input ip daddr {offline} meta l4proto {{ tcp, udp }} th dport 53 drop'")
            client.wait_until_succeeds(
                f"dig +short +tries=1 +time=3 @${zone.vip} {label}.forward.example.org. A | grep -Fx 192.0.2.53",
                timeout=timeout,
            )
        isp.succeed("nft delete table inet forwarders")
    check_sqm()
    if shaped:
        with subtest("stopping and starting SQM removes and restores both queue trees"):
            router.succeed("systemctl stop router-sqm.service")
            for device in devices:
                remaining = qdiscs(device)
                assert not any(q["kind"] == "cake" or q["handle"] == "1:" for q in remaining), remaining
            router.succeed("systemctl start router-sqm.service")
            check_sqm()

        with subtest("router-originated uploads are shaped per path, local LAN replies are not"):
            for p in shaped:
                before_tx = queues("${r.wan}")
                router.succeed(f"{burst} -I {p['source']} 1.1.1.1")
                check_burst("${r.wan}", before_tx, p["name"])
            before_lan = queues("${r.lan}")
            client.succeed(f"{burst} ${zone.vip}")
            check_burst("${r.lan}", before_lan)

    if primary["sqm"]:
        with subtest("approved primary transfers use CAKE in both directions under load"):
            isp.wait_for_unit("iperf3.service")
            primary_transfer("${r.wan}", "upload", "")
            primary_transfer("${r.lan}", "download", "-R")

    with subtest("one address per path handles probes and client NAT, with no route fallback"):
        request = "curl -4fsS --max-time 3 http://1.1.1.1/"
        isp.wait_for_unit("reflector.service")
        wait_for_preferred(primary["name"])
        for i, p in enumerate(paths):
            client.wait_until_succeeds(f"{request} | grep -Fx {p['vip']}", timeout=timeout)
            if shaped:
                # On the shared NIC, unshaped paths must use the bypass in both directions.
                before = {device: queues(device) for device in devices}
                client.succeed(f"{burst} 1.1.1.1")
                for device in devices:
                    check_burst(device, before[device], p["name"] if p["sqm"] else None)
            router.succeed(f"ip -4 route del table {p['table']} default")
            lookup = f"ip -4 route get 1.1.1.1 from {p['source']}"
            router.fail(lookup)
            wait_for_preferred(paths[i + 1]["name"] if i + 1 < len(paths) else None)
            router.fail(lookup)
            if p == primary:
                # All gateways live on the ISP VM, so a leaked fallback reply would succeed.
                if "tcp" in targets:
                    isp.fail(forward)
                if "udp" in targets:
                    check_udp_forward(primary["vip"], allowed=False)
        client.fail(request)

    with subtest("standalone lease and SSH host identity survive sudden power loss"):
        fingerprint = "ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
        host_id = router.succeed(fingerprint).split()[1]
        mac = client.succeed("cat /sys/class/net/eth1/address").strip()
        row = f"grep -F '{lease.ip},{mac},' /var/lib/kea/dhcp4.leases"
        router.succeed(row)
        router.crash()
        router.start()
        router.wait_for_unit("kea-dhcp4-server.service")
        router.succeed(row)
        router.wait_until_succeeds(
            "journalctl -b -u kea-dhcp4-server.service | grep -F 'saw 1 leases'", timeout=timeout
        )
        router.fail("journalctl -b -u kea-dhcp4-server.service | grep -F LEASE_LOAD_ROW_ERROR")
        router.wait_for_unit("sshd.service")
        assert router.succeed(fingerprint).split()[1] == host_id, "SSH host fingerprint changed"
        client.wait_until_succeeds("nc -zw 3 ${zone.addresses.router-01} 22222")
        # Kea and SSH can be up before the RPZs finish loading on this boot.
        router.wait_for_unit("unbound.service", timeout=timedelta(seconds=90))
        wait_for_preferred(primary["name"])
        client.wait_until_succeeds(f"{request} | grep -Fx {primary['vip']}", timeout=timeout)
        if "tcp" in targets:
            assert isp.succeed(forward).strip() == "1.1.1.1"
        if "udp" in targets:
            check_udp_forward(primary["vip"], allowed=True)
        check_sqm()
  ''
  + (import ./probe-failure.nix { inherit r; });
}
