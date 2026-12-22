{ r }:
let
  fiber = r.uplinks.fiber.vip;
  lte = r.uplinks.lte.vip;
in
if !(r.dnsProbes or false) then
  ""
else
  ''
    with subtest("UDP and TCP DNS failures withdraw paths even while both still answer ICMP"):
        def drop_dns(source, transport):
            isp.succeed(f"nft add rule inet loss input ip saddr {source} {transport} dport 53 drop")
            router.succeed(f"ping -4 -c 1 -W 2 -I {source} 1.1.1.1")

        def selection(path):
            router.wait_until_succeeds(
                f"jq -e '.preferred == {json.dumps(path)}' /run/router-wan/status.json"
            )

        isp.succeed("nft add table inet loss",
                    "nft 'add chain inet loss input { type filter hook input priority -10; }'")
        selection("fiber")
        drop_dns("${fiber}", "udp")
        selection("lte")
        client.succeed(request + " | grep -Fx ${lte}")
        drop_dns("${lte}", "tcp")
        selection(None)
        client.fail(request)
        client.succeed("dig +short @${r.zones.home.vip} router.home.arpa | grep -Fx ${r.zones.home.vip}")
        isp.succeed("nft delete table inet loss")
        selection("fiber")
        client.wait_until_succeeds(request + " | grep -Fx ${fiber}")
  ''
