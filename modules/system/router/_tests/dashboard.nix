{ pkgs, r }:
let
  auth = import ./dashboard-auth.nix;
  ui = r.dashboard;
  inherit (ui) domain;
  port = toString ui.port;
in
{
  # Exercise the native ACME bootstrap certificate, never contact a CA,
  # request real DNS changes, or copy production credentials into a test VM.
  guest = {
    security.acme = {
      acceptTerms = true;
      certs.${domain}.dnsProvider = "manual";
    };
    systemd.services."acme-order-renew-${domain}".enable = false;
    systemd.timers."acme-renew-${domain}".enable = false;
    my.router.dashboard.basicAuthFile = pkgs.lib.mkForce "/run/traefik/test.htpasswd";
    systemd.services.traefik.preStart = ''
      echo ${auth.password} | ${pkgs.apacheHttpd}/bin/htpasswd -niB -C 4 ${auth.user} > /run/traefik/test.htpasswd
    '';
  };
  script = ''
    with subtest("the dashboard serves authenticated snapshots on the management LAN only"):
        router.wait_for_unit("acme-${domain}.service", timeout=timeout)
        router.wait_for_unit("router-dashboard.service", timeout=timeout)
        router.wait_for_unit("router-dashboard-http.service", timeout=timeout)
        admin.succeed(f"dig +short @{admin_zone['vip']} ${domain}. A | grep -Fx {node_address}")
        cert_dir = "/var/lib/acme/${domain}"
        ca = router.succeed(f"base64 -w0 {cert_dir}/chain.pem").strip()
        admin.succeed(f"echo {ca} | base64 -d > /run/test-ca.pem")
        origin = "https://${domain}:${port}"
        bind = f"--interface {administrators[0]}" if administrators else ""
        curl = (f"curl -sS --max-time 4 --cacert /run/test-ca.pem {bind} "
                f"--resolve ${domain}:${port}:{node_address}")

        def status_code(path, options=""):
            return admin.succeed(f"{curl} -o /dev/null -w '%{{http_code}}' {options} {origin}{path}").strip()

        # No listener at all until issuance, even with the test CA trusted.
        router.fail("systemctl is-active --quiet traefik.service")
        admin.fail(f"{curl} {origin}/")
        router.succeed(f"touch {cert_dir}/acme-success", "systemctl restart traefik.service")
        router.wait_for_unit("traefik.service", timeout=timeout)
        admin.wait_until_succeeds(f"{curl} -o /dev/null -w '%{{http_code}}' {origin}/ | grep -Fx 401", timeout=timeout)
        for path in ["/events", "/status.json", "/live.js", "/style.css"]:
            assert status_code(path) == "401", path
        assert status_code("/status.json", "-u ${auth.user}:incorrect") == "401"
        login = "${auth.login}"
        assert status_code("/status.json", login + " -X POST") == "405"
        assert status_code("/collector.go", login) == "404"
        assert status_code("/live.js", login) == "200"
        collector = router.succeed("systemctl show -p MainPID --value router-dashboard").strip()
        reader = router.succeed("systemctl show -p MainPID --value router-dashboard-http").strip()
        assert collector != reader
        router.succeed(f"test /proc/{collector}/exe -ef /proc/{reader}/exe",
                       f"grep -Eq '^CapEff:[[:space:]]+0+$' /proc/{reader}/status")
        admin.fail(f"nc -zw 2 {admin_bind} {node_address} 9187")
        active_domain = json.loads(r"""${
          builtins.toJSON { inherit (ui) activeDomain; }
        }""")["activeDomain"]
        gateway_ip = admin_zone["vip"]
        if active_domain:
            admin.succeed(f"dig +short @{gateway_ip} {active_domain}. A | grep -Fx {gateway_ip}")
            active_curl = (f"{curl} --resolve {active_domain}:${port}:{gateway_ip} "
                           f"https://{active_domain}:${port}/status.json")
            admin.succeed(f"{active_curl} -o /dev/null -w '%{{http_code}}' | grep -Fx 401")
            assert json.loads(admin.succeed(f"{active_curl} -f {login}"))["node"] == "${r.node}"
            # A node address must not impersonate the active dashboard.
            assert status_code("/", f"{login} -H 'Host: {active_domain}'") == "404"
        else:
            admin.fail(f"nc -zw 2 {admin_bind} {gateway_ip} ${port}")
        for ssh_port in ssh_ports:
            admin.fail(f"nc -zw 2 {admin_bind} {gateway_ip} {ssh_port}")
        if administrators:
            source = admin.succeed(f"ip -4 route get {node_address}").split(" src ")[1].split()[0]
            if source not in administrators:
                admin.fail(f"nc -zw 2 -s {source} {node_address} ${port}")
                if active_domain:
                    admin.fail(f"nc -zw 2 -s {source} {gateway_ip} ${port}")
        if 80 not in ssh_ports and ${port} != 80:
            admin.fail(f"nc -zw 2 {admin_bind} {node_address} 80")
        for name, machine in clients.items():
            if name != management:
                machine.fail(f"nc -zw 2 {node_address} ${port}")
                if active_domain:
                    machine.fail(f"nc -zw 2 {gateway_ip} ${port}")
        for dest in [node_address, gateway_ip]:
            isp.succeed(f"ip route replace {dest}/32 via {primary['vip']}")
            isp.fail(f"curl -ksS --connect-timeout 2 https://{dest}:${port}/")
            isp.succeed(f"ip route del {dest}/32")

        status = f"{curl} -f {login} {origin}/status.json"
        router.wait_until_succeeds(
            "jq -e '.wanFresh and .dns.active and .firewall.active and "
            f"((.dhcp.leases | length) == {len(lease_checks)})' /run/router-dashboard/status.json",
            timeout=timeout,
        )
        snapshot = json.loads(admin.succeed(status))
        assert snapshot["node"] == "${r.node}" and snapshot["preferred"] == primary["name"]
        assert snapshot["dns"]["encrypted"]
        assert [f.split()[0] for f in snapshot["dns"]["forwarders"]] == forwarders
        expected = [dict(res, zone=name) for name, z in zones.items() if z["dhcp"]
                    for res in z["dhcp"]["reservations"]]
        assert snapshot["dhcp"]["reservations"] == expected
        assert snapshot["firewall"]["deniedInput"] is not None
        assert snapshot["inspection"]["mode"] == "${r.inspection}"
        assert snapshot["inspection"]["active"] == ("${r.inspection}" != "off")
        assert len(snapshot["dhcp"]["leases"] or []) == len(lease_checks)
        assert len(snapshot["paths"]) == len(paths)
        for path in snapshot["paths"]:
            assert path["rxBytes"] is not None and path["txBytes"] is not None, path
            assert not path["sqm"] or path["sqm"]["active"], path
        # History is collected with no browser connected. A first visit should
        # already contain the graph and current status without executing JS.
        router.wait_until_succeeds(
            "jq -e '[.history[]? | select(.download != null)] | length >= 2' /run/router-dashboard/status.json",
            timeout=timeout,
        )
        page = admin.succeed(f"{curl} -f {login} {origin}/")
        assert '/live.js' in page and 'id="download-line" d="M' in page
        assert 'DNS over TLS' in page and "${r.node}" in page
        assert all(res["hostname"] in page for res in expected)
        networks = [ip_network(n["subnet"]) for n in [*zones.values(), *paths]]
        addresses = [p["gateway"] for p in paths] + [f["destination"] for f in forwards]
        addresses += [row["ip"] for row in expected + (snapshot["dhcp"]["leases"] or [])]
        cidrs = [f"{addr}/{next(n.prefixlen for n in networks if ip_address(addr) in n)}" for addr in addresses]
        assert all(cidr in page for cidr in cidrs)
        if snapshot["inspection"]["active"]:
            event = json.dumps({
                "event_type": "alert", "timestamp": "2026-01-02T03:04:05.000000+0000",
                "src_ip": "192.0.2.4", "dest_ip": "198.51.100.5", "payload": "private-fixture",
                "alert": {"severity": 2, "signature": "Dashboard fixture", "action": "allowed"},
            })
            router.succeed(f"echo '{event}' >> /var/log/suricata/eve.json")
            router.wait_until_succeeds(
                "jq -e 'any(.inspection.alerts[]?; .signature == \"Dashboard fixture\")' "
                "/run/router-dashboard/status.json", timeout=timeout
            )
            assert "private-fixture" not in admin.succeed(status)
        # A healthy stream stays open until curl's four-second deadline.
        rc, lines = admin.execute(f"{curl} -Nf {login} '{origin}/events?window=5m' 2>/dev/null")
        assert rc == 28, rc
        updates = [json.loads(line[6:]) for line in lines.splitlines() if line.startswith("data: ")]
        assert len(updates) >= 2 and 0 < updates[1]["timestamp"] - updates[0]["timestamp"] < 3
        assert all(update["window"] == "5m" for update in updates)
        assert 'id="upload-line" d="M' in updates[1]["html"]
        assert all(cidr in updates[1]["html"] for cidr in cidrs)
        assert all(res["hostname"] in updates[1]["html"] for res in expected)
        assert "private-fixture" not in lines

    def check_dashboard_path(expected):
        router.wait_until_succeeds(
            f"jq -e '.wanFresh and .preferred == {json.dumps(expected)}' /run/router-dashboard/status.json",
            timeout=timeout,
        )
        current = json.loads(admin.succeed(status))
        assert current["preferred"] == expected
        if expected is None:
            assert all(p["healthy"] is False for p in current["paths"])
  '';
}
