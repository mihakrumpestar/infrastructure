{ r }:
if !r.dnsProbes then
  ""
else
  ''
    for transport in ("udp", "tcp"):
        with subtest(f"{transport} DNS failures withdraw all paths even while ICMP works"):
            isp.succeed("nft add table inet loss",
                        "nft 'add chain inet loss input { type filter hook input priority -10; }'")
            for p in paths:
                wait_for_preferred(p["name"])
                check_nat(p)
                source = p["source"]
                isp.succeed(f"nft add rule inet loss input ip saddr {source} {transport} dport 53 drop")
                router.succeed(f"ping -4 -c 1 -W 2 -I {source} {endpoint}")
            wait_for_preferred(None)
            client.fail(request)
            admin.succeed(local_query)
            isp.succeed("nft delete table inet loss")
            wait_for_preferred(primary["name"])
            check_nat(primary)
  ''
