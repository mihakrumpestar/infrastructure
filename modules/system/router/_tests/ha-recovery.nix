''
  with subtest("promotion retries a temporarily unavailable conntrackd without admitting traffic"):
      # The crash tests ended with router-01 active and router-02 powered off.
      standby.start()
      wait_for_router(standby, "router-02", owner=False)
      check_role(primary, True)
      # Hide only the control socket. Leave replication and both VRRP links up.
      standby.succeed("mv /run/conntrackd/control /run/conntrackd/held")
      primary.succeed("systemctl stop keepalived")
      standby.wait_until_succeeds(
          "grep -Eq '^[2-4] ' /run/router-ha/attempts && test ! -f /run/router-ha/ready",
          timeout=timeout,
      )
      standby.succeed(f"ip -4 -o addr show dev eth2 | grep -F ' {gateway}/32 '")
      client.fail(request)
      standby.succeed("mv /run/conntrackd/held /run/conntrackd/control")
      check_role(standby, True)
      standby.succeed("test ! -e /run/router-ha/attempts && test ! -e /run/router-ha/degraded")
      translated("fiber")
      primary.succeed("systemctl start keepalived")
      check_role(primary, False)

  with subtest("an incomplete snapshot keeps forwarding closed and eventually withdraws all VIPs"):
      # Simulate the point just after a snapshot was taken but a required
      # tuple vanished from the external cache. Use real commit and kernel
      # verification on every retry. A fresh (empty) snapshot would pass.
      missing = f"udp src={client_ip} dst={endpoint} sport=29004 dport=29004 mark={uplinks['fiber']['table']}"
      standby.succeed(
          "cd /run/router-ha && (flock 9 && test -f master && "
          f"echo '{missing}' > expected && rm verified ready) 9>transition.lock"
      )
      standby.wait_until_succeeds(
          "journalctl -b -u router-ha-reconcile.service -o cat --no-pager "
          "| grep -F 'incomplete conntrack import:'",
          timeout=timeout,
      )
      standby.wait_until_succeeds(
          "grep -Eq '^[2-4] ' /run/router-ha/attempts && test ! -f /run/router-ha/ready",
          timeout=timeout,
      )
      standby.succeed(f"grep -Fx '{missing}' /run/router-ha/expected")
      client.fail(request)
      standby.wait_until_succeeds(
          "test -f /run/router-ha/degraded && test ! -f /run/router-ha/master",
          timeout=timeout,
      )
      check_role(standby, False)
      check_role(primary, True)
      translated("fiber")

  with subtest("the import fault survives a keepalived restart until an explicit reset"):
      standby.succeed(
          "systemctl restart keepalived",
          "test -f /run/router-ha/degraded && test ! -f /run/router-ha/ready",
      )
      check_role(standby, False)
      check_role(primary, True)
      translated("fiber")
      standby.succeed(
          "systemctl stop keepalived && rm /run/router-ha/degraded && systemctl start keepalived"
      )
      check_role(standby, False)
      check_role(primary, True)
''
