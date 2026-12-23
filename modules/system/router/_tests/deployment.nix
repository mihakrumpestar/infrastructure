{ pkgs, r }:
let
  zone = r.zones.home;
  dnsServer = if zone.dhcp.dnsServer == null then zone.vip else zone.dhcp.dnsServer;
  wan = r.uplinks;
  rates =
    if (r.fiberSqm or null) == null then
      { }
    else
      {
        ${r.wan} = r.fiberSqm.uploadKbit;
        ${r.lan} = r.fiberSqm.downloadKbit;
      };
  upstream = ip: {
    address = ip;
    prefixLength = 24;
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
      # Use deterministic names for precedence tests alongside the real RPZs.
      my.router = {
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
      systemd.services.reflector = import ./reflector.nix pkgs;
      systemd.services.iperf3 = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.iperf3}/bin/iperf3 -4 -s";
      };
      networking.interfaces.eth1.ipv4.addresses = [
        (upstream wan.fiber.gateway)
        (upstream wan.lte.gateway)
      ]
      ++
        map
          (address: {
            inherit address;
            prefixLength = 32;
          })
          (
            r.targets or [
              "1.1.1.1"
              "9.9.9.9"
            ]
          );
      networking.firewall.enable = false;
    };
    client = {
      virtualisation.interfaces.eth1.vlan = 2;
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
    rates: dict[str, int] = ${builtins.toJSON rates}

    def qdiscs(device):
        return json.loads(router.succeed(f"tc -s -j qdisc show dev {device}"))

    def queues(device):
        stats = qdiscs(device)
        by_handle = {q["handle"]: q for q in stats}
        root, cake, bypass = (by_handle[h] for h in ("1:", "10:", "20:"))
        assert root["kind"] == "prio" and root["root"] and root["options"]["bands"] == 2, stats
        assert root["options"]["priomap"] == [1] * 16, root
        assert cake["kind"] == "cake" and cake["parent"] == "1:1", stats
        # tc reports bytes per second, not kbit/s.
        options = cake["options"]
        assert options["bandwidth"] * 8 == rates[device] * 1000, cake
        assert options["diffserv"] == "besteffort" and options["split_gso"], cake
        assert (options["overhead"], options["mpu"]) == (44, 84), cake
        if device == "${r.wan}":
            assert options["nat"] and options["flowmode"] == "dual-srchost", cake
        else:
            assert options["ingress"] and options["flowmode"] == "dual-dsthost", cake
        assert bypass["kind"] == "fq_codel" and bypass["parent"] == "1:2", stats
        return cake["bytes"], bypass["bytes"]

    def check_sqm():
        if not rates:
            router.fail("systemctl is-active --quiet router-sqm.service")
            return
        router.wait_for_unit("router-sqm.service")
        for device in rates:
            queues(device)

    def check_bypass(device, before):
        cake, bypass = queues(device)
        # The echo burst carries 19,200 payload bytes each way. Allow unrelated
        # health probes, but not the burst itself, to pass through CAKE.
        assert 0 <= cake - before[0] < 4096, (device, before, cake, bypass)
        assert bypass - before[1] >= 19200, (device, before, cake, bypass)

    # 1.1.1.1 is an isolated alias on the ISP VM, never the public host.
    burst = "ping -4 -n -q -c 16 -s 1200 -i 0.1 -W 1"
    sample = "LC_ALL=C ping -4 -n -q -c 8 -i 0.2 -W 1 1.1.1.1"

    def avg_ms(summary):
        return float(summary.split(" = ")[-1].split("/")[1])

    def fiber_transfer(device, direction, flag):
        idle = avg_ms(client.succeed(sample))
        before, _ = queues(device)
        loaded = avg_ms(client.succeed(
            f"timeout -k 2 15 iperf3 -4 -c 1.1.1.1 -J -t 4 {flag} > /run/transfer.json & "
            f"pid=$!; sleep 1; {sample} && kill -0 $pid && wait $pid"
        ))
        result = json.loads(client.succeed("cat /run/transfer.json"))
        received = result["end"]["sum_received"]
        after, _ = queues(device)
        # Compare actual delivered TCP payload with the corresponding egress
        # counter, not a throughput or latency target on a virtual CPU.
        assert after - before >= received["bytes"] > 0, (device, before, after, received)
        print(f"Fiber {direction}: {received['bits_per_second'] / 1e6:.2f} Mbit/s, "
              f"mean RTT idle {idle:.3f} ms, loaded {loaded:.3f} ms, "
              f"{device} CAKE {after - before} bytes")

    start_all()
    router.wait_for_unit("multi-user.target")
    router.wait_for_unit("router-wan.service")
    if dns_probes:
        isp.wait_for_unit("unbound.service", timeout=timeout)
    print(router.succeed("ip -br -4 addr show"))
    for path, gateway in [("${wan.fiber.vip}", "${wan.fiber.gateway}"),
                          ("${wan.lte.vip}", "${wan.lte.gateway}")]:
        router.wait_until_succeeds(
            f"ip -4 -o addr show dev ${r.wan} | grep -F ' {path}/24 '", timeout=timeout
        )
        router.wait_until_succeeds(
            f"ip -4 route get 1.1.1.1 from {path} | grep -F 'via {gateway} dev ${r.wan}'",
            timeout=timeout,
        )
        if dns_probes:
            for transport in ("+notcp", "+tcp"):
                rc, response = router.execute(
                    f"dig -r -4 -b {path} @1.1.1.1 . SOA {transport} "
                    "+time=1 +tries=1 +noedns +ignore +noall +answer"
                )
                assert rc == 0 and "IN SOA" in " ".join(response.split()), (path, transport, response)
    addresses = router.succeed("ip -4 -o address show dev ${r.wan} scope global").splitlines()
    assert {line.split()[3] for line in addresses} == {
        "${wan.fiber.vip}/24", "${wan.lte.vip}/24"
    }, addresses
    router.wait_until_succeeds("jq -e '.preferred == \"fiber\"' /run/router-wan/status.json", timeout=timeout)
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
    if rates:
        with subtest("stopping and starting SQM removes and restores both queue trees"):
            router.succeed("systemctl stop router-sqm.service")
            for device in rates:
                remaining = qdiscs(device)
                assert not any(q["kind"] == "cake" or q["handle"] == "1:" for q in remaining), remaining
            router.succeed("systemctl start router-sqm.service")
            check_sqm()

        with subtest("router-originated fiber uploads are shaped, local LAN replies are not"):
            before_tx, _ = queues("${r.wan}")
            router.succeed(f"{burst} -I ${wan.fiber.vip} 1.1.1.1")
            assert queues("${r.wan}")[0] - before_tx >= 19200
            before_lan = queues("${r.lan}")
            client.succeed(f"{burst} ${zone.vip}")
            check_bypass("${r.lan}", before_lan)

        with subtest("approved fiber transfers use CAKE in both directions under load"):
            isp.wait_for_unit("iperf3.service")
            fiber_transfer("${r.wan}", "upload", "")
            fiber_transfer("${r.lan}", "download", "-R")

    with subtest("one address per path handles probes and client NAT, with no route fallback"):
        request = "curl -4fsS --max-time 3 http://1.1.1.1/"
        isp.wait_for_unit("reflector.service")
        client.succeed(request + " | grep -Fx ${wan.fiber.vip}")
        router.succeed("ip -4 route del table 101 default")
        router.fail("ip -4 route get 1.1.1.1 from ${wan.fiber.vip}")
        client.wait_until_succeeds(request + " | grep -Fx ${wan.lte.vip}")
        router.fail("ip -4 route get 1.1.1.1 from ${wan.fiber.vip}")

    if rates:
        with subtest("LTE requests and replies bypass fiber shaping on the same interfaces"):
            before_lte = {device: queues(device) for device in rates}
            client.succeed(f"{burst} 1.1.1.1")
            for device in rates:
                check_bypass(device, before_lte[device])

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
        router.fail("journalctl -b -u kea-dhcp4-server.service | grep -F LEASE_LOAD_ROW_ERROR")
        router.succeed("journalctl -b -u kea-dhcp4-server.service | grep -F 'saw 1 leases'")
        router.wait_for_unit("sshd.service")
        assert router.succeed(fingerprint).split()[1] == host_id, "SSH host fingerprint changed"
        client.wait_until_succeeds("nc -zw 3 ${zone.addresses.router-01} 22222")
        client.wait_until_succeeds(request + " | grep -Fx ${wan.fiber.vip}", timeout=timeout)
        check_sqm()
  ''
  + (import ./probe-failure.nix { inherit r; });
}
