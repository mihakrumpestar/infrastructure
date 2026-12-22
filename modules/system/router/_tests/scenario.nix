{
  site,
  endpoint,
  pair,
}:
''
  import json
  from datetime import timedelta

  site = json.loads(r"""${builtins.toJSON site}""")
  ha = site["mode"] == "ha"
  endpoint = "${endpoint}"
  routers = ${if pair then "[router_01, router_02]" else "[router_01]"}

  timeout = timedelta(seconds=60)
  home = site["zones"]["home"]
  gateway = home["vip"]
  uplinks = site["uplinks"]
  url = f"http://{endpoint}/"
  request = f"curl -4fsS --max-time 3 {url}"
  status = "/run/router-wan/status.json"
  kea_log = "journalctl -b -u kea-dhcp4-server.service --no-pager -o cat"


  def kea_state(router, state):
      # Check only the latest transition: pre-failure messages remain in the
      # surviving server's journal after the other router rejoins.
      router.wait_until_succeeds(
          f"{kea_log} | grep -F HA_STATE_TRANSITION | tail -n 1 | grep -F ' to {state} state'",
          timeout=timeout,
      )


  def preferred(router, path):
      router.wait_until_succeeds(
          f"""jq -e 'has("preferred") and .preferred == {json.dumps(path)}' {status}""",
          timeout=timeout,
      )
      if path:
          router.succeed(
              f"ip -4 route show default | grep -F 'via {uplinks[path]['gateway']} dev eth1'"
          )
      else:
          router.succeed('test -z "$(ip -4 route show default)"')


  def check_role(router, active):
      for zone in [*uplinks.values(), *site["zones"].values()]:
          interface = zone.get("interface", site["wan"])
          match = f"ip -4 -o addr show dev {interface} | grep -F ' {zone['vip']}/32 '"
          if active:
              router.wait_until_succeeds(match, timeout=timeout)
          else:
              router.fail(match)
      if ha and active:
          router.wait_until_succeeds("test -f /run/router-ha/ready", timeout=timeout)


  def wait_for_router(router, name, owner):
      router.wait_for_unit("router-wan.service", timeout=timeout)
      preferred(router, "fiber")
      networks = [*uplinks.values(), *site["zones"].values()]
      if ha:
          networks.append(site["sync"])
      for zone in networks:
          interface = zone.get("interface", site["wan"])
          router.wait_until_succeeds(
              f"ip -4 -o addr show dev {interface} | grep -F ' {zone['addresses'][name]}/24 '",
              timeout=timeout,
          )
      if ha:
          for unit in ["keepalived", "conntrackd"]:
              router.wait_until_succeeds(f"systemctl is-active --quiet {unit}.service", timeout=timeout)
      check_role(router, owner)
      router.wait_for_unit("unbound.service", timeout=timeout)
      router.wait_for_unit("kea-dhcp4-server.service", timeout=timeout)
      assert not router.succeed("ss -H -ltn 'sport = :9100'").strip()


  def lease():
      client.wait_until_succeeds(
          f"ip -4 route show default | grep -F 'via {gateway} dev eth1'", timeout=timeout
      )
      client.wait_until_succeeds(
          "networkctl --no-pager status eth1 | awk '$1 == \"DNS:\" {print $2}' "
          f"| grep -Fx {gateway}",
          timeout=timeout,
      )
      address = client.succeed("ip -4 -o addr show dev eth1 scope global").split()[3]
      assert address.startswith("10.77.1.") and address.endswith("/24"), address
      ip = address.split("/")[0]
      assert 100 <= int(ip.split(".")[-1]) <= 199, ip
      return ip


  def dns():
      records = {"router": gateway, "home": gateway}
      for reservation in home["dhcp"]["reservations"]:
          records[reservation["hostname"]] = reservation["ip"]
      for name in ["router-01", "router-02"][: len(routers)]:
          records[name] = home["addresses"][name]
      if ha:
          records["iot"] = site["zones"]["iot"]["vip"]
      for name, address in records.items():
          client.wait_until_succeeds(
              f"dig +short +tries=1 +time=1 @{gateway} {name}.home.arpa. A | grep -Fx {address}",
              timeout=timeout,
          )
      client.succeed(
          f"dig +tries=1 +time=2 @{gateway} blocked.test. A | grep -F 'status: NXDOMAIN'"
      )


  def translated(path):
      client.wait_until_succeeds(
          f"{request} | grep -Fx {uplinks[path]['vip']}", timeout=timeout
      )


  def external_dns(label, path, owner):
      name = f"{label}.wan.example.org."
      source = uplinks[path]["addresses"][owner]
      client.wait_until_succeeds(
          f"dig +short +tries=1 +time=2 @{gateway} {name} A | grep -Fx {endpoint}",
          timeout=timeout,
      )
      remote.wait_until_succeeds(
          f"journalctl -b -u coredns.service -o cat | grep -Fi '{source} A {name} NOERROR'",
          timeout=timeout,
      )


  def wait_for_event(router, sid, action, port=None):
      match_port = f" and .src_port == {port}" if port is not None else ""
      router.wait_until_succeeds(
          f"""jq -se 'any(.[]; .event_type == "alert" and .alert.signature_id == {sid} """
          f"""and .alert.action == "{action}"{match_port})' /var/log/suricata/eve.json""",
          timeout=timeout,
      )


  def idle_stream(replica, path, port, mark):
      remote.succeed("rm -f /run/resume")
      stream = f"/run/stream-{port}"
      client.succeed(
          f"systemd-run --unit=hold-{port} curl -4fsSN --max-time 180 --local-port {port} "
          f"-o {stream} {url}hold"
      )
      client.wait_until_succeeds(
          f"grep -Fx {uplinks[path]['vip']} {stream}", timeout=timeout
      )
      if replica is not None:
          replica.wait_until_succeeds(
              "conntrackd -C /etc/conntrackd/conntrackd.conf -e "
              f"| grep ESTABLISHED | grep -F 'sport={port} ' | grep -w 'mark={mark}'",
              timeout=timeout,
          )
      client.fail(f"grep -Fx resumed {stream}")
      return stream


  def resume_stream(stream):
      remote.succeed("touch /run/resume")
      client.wait_until_succeeds(f"grep -Fx resumed {stream}", timeout=timeout)


  def lte_packets(direction):
      return (f"nft -j list counter inet router lte_{direction} "
              "| jq -e '.nftables[] | select(.counter) | .counter.packets'")


  def probes(isp, reachable):
      # Keep both Ethernet links, the gateway and the separate web endpoint
      # alive. A failed HTTP request must be a router decision, not a dead ISP.
      action = "del" if reachable else "add"
      for target in site["targets"]:
          isp.succeed(f"ip route {action} blackhole {target}/32")
      isp.succeed("grep -x 1 /sys/class/net/eth1/carrier", f"nc -zw 2 {endpoint} 80")


  with subtest("bring up the isolated transit network and elect router-01 first"):
      for machine_node in [remote, fiber, lte]:
          machine_node.start()
      for machine_node in [remote, fiber, lte]:
          machine_node.wait_for_unit("multi-user.target", timeout=timeout)
      remote.wait_for_unit("reflector.service", timeout=timeout)
      remote.wait_for_unit("coredns.service", timeout=timeout)
      for isp in [fiber, lte]:
          isp.wait_until_succeeds(f"nc -zw 2 {endpoint} 80", timeout=timeout)
      primary = routers[0]
      primary.start()
      wait_for_router(primary, "router-01", owner=True)
      if ha:
          standby = routers[1]
          standby.start()
          wait_for_router(standby, "router-02", owner=False)
          check_role(primary, True)

  with subtest("real DHCP lease, local DNS, management access and fiber SNAT"):
      client.start()
      client.wait_for_unit("systemd-networkd.service", timeout=timeout)
      client_ip = lease()
      dns()
      translated("fiber")
      external_dns("initial", "fiber", "router-01")
      for name in ["router-01", "router-02"][: len(routers)]:
          client.wait_until_succeeds(
              f"nc -zw 2 {home['addresses'][name]} 22222", timeout=timeout
          )
          client.fail(f"nc -zw 2 {home['addresses'][name]} 9100")
      client.fail(f"nc -zw 2 {gateway} 22222")
      for isp, path in [(fiber, "fiber"), (lte, "lte")]:
          wan_ip = uplinks[path]["addresses"]["router-01"]
          isp.fail(f"nc -zw 2 {wan_ip} 22222", f"nc -zw 2 {wan_ip} 53")

  if ha:
      with subtest("the owner reconciles a lost forwarding readiness marker"):
          primary.succeed("rm /run/router-ha/ready")
          primary.wait_until_succeeds(
              "test -f /run/router-ha/ready && systemctl is-active --quiet keepalived.service "
              "&& systemctl is-active --quiet conntrackd.service",
              timeout=timeout,
          )
          check_role(primary, True)
          check_role(standby, False)
          translated("fiber")
          for node in routers:
              kea_state(node, "HOT-STANDBY")

      with subtest("the standby mirrors the lease but cannot forward client traffic"):
          mac = client.succeed("cat /sys/class/net/eth1/address").strip()
          standby.wait_until_succeeds(
              f"grep -F '{client_ip},{mac},' /var/lib/kea/dhcp4.leases", timeout=timeout
          )
          client.succeed(f"ip route add {endpoint}/32 via {home['addresses']['router-02']}")
          client.fail(request)
          client.succeed(f"ip route del {endpoint}/32")
          translated("fiber")

      with subtest("a real tagged client can reach local DNS, not management, home or WAN"):
          iot_gateway = site["zones"]["iot"]["vip"]
          client.succeed(
              "ip netns add iot",
              "ip link add link eth1 name iot20 type vlan id 20",
              "ip link set iot20 netns iot",
              "ip -n iot addr add 10.77.20.50/24 dev iot20",
              "ip -n iot link set iot20 up",
              f"ip -n iot route add default via {iot_gateway}",
              f"ip netns exec iot ping -c1 -W2 {iot_gateway}",
              f"ip netns exec iot dig +short @{iot_gateway} iot.home.arpa. A | grep -Fx {iot_gateway}",
          )
          client.fail(
              f"ip netns exec iot nc -zw 2 {home['addresses']['router-01']} 22222",
              f"ip netns exec iot ping -c1 -W2 {client_ip}",
              f"ip netns exec iot {request}",
              "ping -c1 -W2 10.77.20.50",
          )

  with subtest("loss beyond the fiber gateway selects LTE without losing Ethernet"):
      probes(fiber, False)
      for node in routers:
          preferred(node, "lte")
          node.succeed("grep -x 1 /sys/class/net/eth1/carrier")
      translated("lte")
      external_dns("failover", "lte", "router-01")

  active = primary
  if ha:
      with subtest("abrupt loss of the owner while a translated LTE connection is idle"):
          stream = idle_stream(standby, "lte", 29001, 102)
          check_role(standby, False)
          primary.crash()
          active = standby
          check_role(active, True)
          preferred(active, "lte")
          resume_stream(stream)
          translated("lte")
          dns()

      with subtest("router-02 enforces the promoted signature after LTE takeover"):
          client.fail(f"{request}fixture-promoted")
          wait_for_event(active, 1000002, "blocked")
          translated("lte")

      with subtest("reacquire the replicated dynamic lease from the surviving server"):
          client.succeed("networkctl down eth1")
          client.wait_until_succeeds(
              'test -z "$(ip -4 -o addr show dev eth1 scope global)"', timeout=timeout
          )
          # Kea will not promote on a missed heartbeat alone: it needs DHCP
          # retransmissions from two clients. Neither client uses a static IP.
          printer = home["dhcp"]["reservations"][0]
          client.succeed(
              "networkctl up eth1",
              f"ip link add link eth1 name printer address {printer['mac']} type macvlan mode bridge",
          )
          client.wait_until_succeeds(
              f"ip -4 -o addr show dev printer | grep -F ' {printer['ip']}/24 '", timeout=timeout
          )
          client.succeed("ip link del printer")
          assert lease() == client_ip
          translated("lte")

  with subtest("both paths down deny new connections without losing local DNS"):
      probes(lte, False)
      preferred(active, None)
      client.fail(request)
      dns()

  with subtest("restore LTE, then wait for stable fiber before switching new flows"):
      probes(lte, True)
      preferred(active, "lte")
      translated("lte")
      held_lte = idle_stream(None, "lte", 29003, 102)
      probes(fiber, True)
      active.wait_until_succeeds(
          f"""jq -e '.paths.fiber.healthy and .preferred == "lte"' {status}""",
          timeout=timeout,
      )
      preferred(active, "fiber")
      active.succeed(f"jq -e '.paths.fiber.stableSeconds >= {site['recoverySeconds']}' {status}")
      translated("fiber")
      external_dns("recovery", "fiber", "router-02" if ha else "router-01")

  with subtest("an established LTE stream and its ACKs stay on LTE after fiber recovery"):
      # Only forwarded packets count, not the router's own periodic probes.
      before = {direction: int(active.succeed(lte_packets(direction))) for direction in ("tx", "rx")}
      resume_stream(held_lte)
      for direction, count in before.items():
          active.wait_until_succeeds(
              f'test "$({lte_packets(direction)})" -gt {count}', timeout=timedelta(seconds=5)
          )
      translated("fiber")

  if ha:
      with subtest("both uplinks recover while Kea still serves in partner-down mode"):
          active.wait_until_succeeds(
              f"jq -e '.paths.fiber.healthy and .paths.lte.healthy' {status}",
              timeout=timeout,
          )
          kea_state(active, "PARTNER-DOWN")

      with subtest("router-01 rejoins and restores Kea contact without preempting router-02"):
          primary.start()
          wait_for_router(primary, "router-01", owner=False)
          primary.fail(f"{kea_log} | grep -F LEASE_LOAD_ROW_ERROR")
          primary.wait_until_succeeds(f"{kea_log} | grep -F HA_SYNC_SUCCESSFUL", timeout=timeout)
          for node in routers:
              kea_state(node, "HOT-STANDBY")
          check_role(primary, False)
          check_role(standby, True)
          translated("fiber")

      with subtest("router-01 takes back a newly replicated idle fiber connection"):
          stream = idle_stream(primary, "fiber", 29002, 101)
          check_role(primary, False)
          check_role(standby, True)
          standby.crash()
          check_role(primary, True)
          preferred(primary, "fiber")
          resume_stream(stream)
          translated("fiber")
          dns()
''
