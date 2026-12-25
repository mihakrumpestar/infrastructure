{ pkgs, host }:
let
  # VDE networks, not 802.1Q tags. Each ISP gets its own physical link.
  # The upstreams route (never NAT) to a third, isolated "Internet" switch.
  wan = 1;
  lan = 2;
  internet = 3;
  backup = 4;
  isolated = 5;
  nic = vlan: {
    inherit vlan;
    assignIP = false;
  };
  address = ip: {
    address = ip;
    prefixLength = 24;
  };
  upstream = link: gateway: outside: {
    virtualisation.interfaces = {
      eth1 = nic link;
      eth2 = nic internet;
    };
    networking.firewall.enable = false;
    boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
    networking.interfaces = {
      eth1.ipv4.addresses = [ (address gateway) ];
      eth2.ipv4.addresses = [ (address outside) ];
    };
    environment.systemPackages = [ pkgs.netcat-openbsd ];
  };
  test =
    {
      pair ? false,
      inspection ? false,
    }:
    let
      site = import ./site.nix { inherit pair; };
      solo = !pair && !inspection;
      blocked = "203.0.113.81";
      # Only the remote VM has this zone. Distinct names force new lookups
      # through the router's resolver as the preferred WAN changes.
      authority = pkgs.writeText "wan.example.org.zone" ''
        $ORIGIN wan.example.org.
        $TTL 60
        @ IN SOA ns hostmaster 1 60 60 60 60
        @ IN NS ns
        ns IN A ${endpoint}
        initial IN A ${endpoint}
        failover IN A ${endpoint}
        recovery IN A ${endpoint}
        trial IN A ${endpoint}
      '';
      policy =
        if inspection || pair then
          {
            inspection = "block";
            rulesFile = ./inspection.rules;
            inspectSids = [ 1000002 ];
            blockedAddresses = [ blocked ];
          }
        else
          { };
      router =
        node:
        let
          dashboard = {
            domain = "${node}.lab.example.org";
            activeDomain = "router.lab.example.org";
            port = 443;
            basicAuthFile = "/run/traefik/test.htpasswd";
          };
          fixture = import ./dashboard.nix {
            inherit pkgs;
            r = { inherit dashboard; };
          };
        in
        {
          imports = [ ../_module.nix ] ++ pkgs.lib.optional pair fixture.guest;
          services.openssh.ports = [ 2207 ];
          my.router =
            site
            // policy
            // pkgs.lib.optionalAttrs pair { inherit dashboard; }
            // {
              inherit node;
            };
          virtualisation.interfaces = {
            eth1 = nic wan;
            eth2 = nic lan;
            eth3 = nic backup;
          }
          // pkgs.lib.optionalAttrs (!pair) { eth4 = nic isolated; };
          services.unbound.settings = {
            server.domain-insecure = [ "wan.example.org." ];
            stub-zone = [
              {
                name = "wan.example.org.";
                stub-addr = endpoint;
              }
            ];
          };
          environment.systemPackages = [
            pkgs.jq
            pkgs.nftables
          ];
        }
        // (
          if solo then
            {
              specialisation.confirmed.configuration.my.router.blockedDomains = [ "trial.wan.example.org" ];
              specialisation.lockout.configuration = {
                my.router.administrators = [ "10.77.1.40" ];
                # Only the second trial holds the real switch lock past expiry.
                system.activationScripts.slowTrial = ''
                  if test -f /run/slow-trial; then
                    ${pkgs.systemd}/bin/systemctl is-active router-rollback.timer > /run/observed-timer
                    ${pkgs.coreutils}/bin/sleep 15
                  fi
                '';
              };
            }
          else
            { }
        );
      fiberOutside = "203.0.113.1";
      lteOutside = "203.0.113.2";
      endpoint = "203.0.113.80";
    in
    pkgs.testers.runNixOSTest {
      name =
        if inspection then
          "router-inspection"
        else if pair then
          "router-pair"
        else
          "router-solo";
      sshBackdoor.enable = false;
      nodeDefaults = {
        # Non-empty vlans would implicitly configure 192.168.N.M on ethN.
        virtualisation.vlans = [ ];
        virtualisation.restrictNetwork = true;
        networking.useDHCP = false;
      };
      nodes = {
        edge-west = router "edge-west";
        fiber = upstream wan site.uplinks.fiber.gateway fiberOutside;
        lte = upstream backup site.uplinks.lte.gateway lteOutside;
        remote = {
          virtualisation.interfaces.eth1 = nic internet;
          networking.interfaces.eth1.ipv4 = {
            addresses = map address ([ endpoint ] ++ site.targets ++ (if inspection then [ blocked ] else [ ]));
            # No route back to LAN clients: only translated traffic can work.
            routes = [
              ((address "192.0.2.0") // { via = fiberOutside; })
              ((address "198.51.100.0") // { via = lteOutside; })
            ];
          };
          networking.firewall.allowedTCPPorts = [
            53
            80
          ];
          networking.firewall.allowedUDPPorts = [ 53 ];
          services.coredns = {
            enable = true;
            config = ''
              wan.example.org {
                file ${authority}
                log . "{remote} {type} {name} {rcode}"
              }
            '';
          };
          systemd.services.reflector = import ./reflector.nix pkgs 80;
        };
        client = {
          virtualisation.interfaces = {
            eth1 = nic lan;
          }
          // pkgs.lib.optionalAttrs (!pair) {
            eth2 = nic isolated;
          };
          systemd.network = {
            enable = true;
            networks."10-home" = {
              matchConfig.Name = "eth1";
              DHCP = "ipv4";
              dhcpV4Config.SendRelease = false;
            };
            networks."10-isolated" = pkgs.lib.mkIf (!pair) {
              matchConfig.Name = "eth2";
              DHCP = "ipv4";
              dhcpV4Config = {
                UseRoutes = false;
                UseGateway = false;
                UseDNS = false;
              };
            };
            # A second DHCP identity for Kea's two-client failover threshold.
            networks."10-printer" = {
              matchConfig.Name = "printer";
              DHCP = "ipv4";
              dhcpV4Config = {
                ClientIdentifier = "mac";
                UseRoutes = false;
                UseGateway = false;
                UseDNS = false;
              };
            };
          };
          environment.systemPackages = [
            pkgs.curl
            pkgs.dig
            pkgs.netcat-openbsd
          ];
        };
      }
      // (if pair then { edge-east = router "edge-east"; } else { });

      testScript =
        import ./scenario.nix { inherit site endpoint pair; }
        + (if pair then import ./ha-recovery.nix else "")
        + (
          if inspection then
            ''
              with subtest("only the approved SID blocks traffic on queue zero"):
                  primary.wait_for_unit("suricata.service", timeout=timeout)
                  primary.wait_until_succeeds(
                      "grep -Eq '^[[:space:]]*0[[:space:]]' /proc/net/netfilter/nfnetlink_queue",
                      timeout=timeout,
                  )
                  client.succeed(f"{request}fixture-advisory | grep -Fx {uplinks['fiber']['vip']}")
                  wait_for_event(primary, 1000001, "allowed")
                  client.fail(f"{request}fixture-promoted")
                  wait_for_event(primary, 1000002, "blocked")
                  log_command = "journalctl -u reflector.service -o cat --no-pager"
                  remote.succeed(f"{log_command} | grep -F 'GET /fixture-advisory '")
                  remote.fail(f"{log_command} | grep -F 'GET /fixture-promoted '")

              with subtest("a stalled listener builds a backlog without admitting blocked traffic"):
                  translated("fiber")
                  client.succeed(f"ping -4 -n -c1 -W1 {endpoint}")
                  fiber.succeed("ping -4 -n -c1 -W1 ${blocked}")
                  pid_command = "systemctl show -p MainPID --value suricata.service"
                  old_pid = int(primary.succeed(pid_command))
                  assert old_pid > 0
                  primary.succeed(f"kill -STOP {old_pid}")
                  # Preload a bounded burst on the isolated link while the
                  # listener cannot issue verdicts. A full queue may fail open.
                  burst = "ping -4 -n -q -c 512 -l 512 -s 512 -W 0.25 -w 2"
                  client.succeed(f"{burst} {endpoint} || test $? -eq 1")
                  backlog = "awk '$1 == 0 {print $3}' /proc/net/netfilter/nfnetlink_queue"
                  queued = int(primary.succeed(backlog))
                  assert queued > 0, queued
                  # No deadline here: even one reply must fail the test.
                  rc, output = client.execute("ping -4 -n -q -c 64 -l 64 -W 0.25 ${blocked}")
                  assert rc == 1, output
                  # The denied burst must not enter the queue. Allow a few
                  # retransmits from the preceding HTTP connections.
                  after_denials = int(primary.succeed(backlog))
                  assert queued <= after_denials < queued + 4, (queued, after_denials)
                  primary.wait_until_succeeds(
                      f"pid=$({pid_command}); test $pid -gt 0 && test $pid -ne {old_pid} && "
                      "grep -Eq '^[[:space:]]*0[[:space:]]' /proc/net/netfilter/nfnetlink_queue",
                      timeout=timedelta(seconds=20),
                  )
                  translated("fiber")
                  # A prior blocked request can be retransmitted during the
                  # listener-absent fail-open window. Correlate each phase by
                  # URI; all still match the same unanchored SID 1000002.
                  client.fail(f"curl -4fsS --max-time 3 --local-port 29004 {url}fixture-promoted-recovered")
                  wait_for_event(primary, 1000002, "blocked", port=29004)
                  remote.fail(f"{log_command} | grep -F 'GET /fixture-promoted-recovered '")

              with subtest("queue bypass preserves the independent firewall policy"):
                  primary.succeed("systemctl stop suricata.service")
                  primary.fail("systemctl is-active --quiet suricata.service")
                  primary.fail("grep -Eq '^[[:space:]]*0[[:space:]]' /proc/net/netfilter/nfnetlink_queue")
                  client.succeed(f"{request}fixture-promoted-bypass | grep -Fx {uplinks['fiber']['vip']}")
                  remote.wait_until_succeeds(
                      f"{log_command} | grep -Fx 'GET /fixture-promoted-bypass HTTP/1.1'", timeout=timeout
                  )
                  fiber.succeed("nc -zw 2 ${blocked} 80")
                  client.fail("curl -fsS --max-time 3 http://${blocked}/")
                  fiber.fail(f"nc -zw 2 {uplinks['fiber']['addresses']['edge-west']} 9100")
            ''
          else if solo then
            ''
              with subtest("controller stop closes forwarding; a reload restores the chosen LTE path"):
                  primary.succeed("systemctl stop router-wan.service")
                  primary.fail("systemctl is-active --quiet router-wan.service")
                  primary.succeed('test -z "$(ip -4 route show default)"')
                  client.fail(request)
                  primary.succeed("systemctl start router-wan.service")
                  preferred(primary, "fiber")
                  translated("fiber")
                  probes(fiber, False)
                  preferred(primary, "lte")
                  translated("lte")
                  primary.succeed("systemctl reload nftables.service")
                  preferred(primary, "lte")
                  translated("lte")
                  probes(fiber, True)
                  preferred(primary, "fiber")
                  translated("fiber")

              with subtest("unconfirmed administrator lockout rolls back without SSH access"):
                  ssh = f"nc -zw 2 {home['addresses']['edge-west']} 2207"
                  client.succeed(ssh)
                  previous = primary.succeed("readlink -f /run/current-system").strip()
                  lockout = "/run/booted-system/specialisation/lockout"
                  primary.succeed(
                      f"router-trial start {lockout} 25",
                      "systemctl is-active --quiet router-rollback.timer",
                      f"test /run/current-system -ef {lockout}",
                  )
                  client.fail(ssh)
                  primary.succeed("systemctl is-active --quiet router-rollback.timer")
                  # Do not activate or confirm anything over the test console.
                  client.wait_until_succeeds(ssh, timeout=timeout)
                  primary.wait_until_succeeds(f"test /run/current-system -ef {previous}", timeout=timeout)
                  primary.wait_until_succeeds("! systemctl is-active --quiet router-rollback.timer", timeout=timeout)
                  preferred(primary, "fiber")
                  translated("fiber")

              with subtest("expired trial retries rollback after the activation lock is released"):
                  primary.wait_until_succeeds(
                      "! systemctl is-active --quiet router-rollback.service", timeout=timeout
                  )
                  primary.succeed("touch /run/slow-trial")
                  primary.fail(f"router-trial start {lockout} 10")
                  primary.succeed("grep -Fx active /run/observed-timer")
                  rollback_log = "journalctl -b -u router-rollback.service --no-pager -o cat"
                  for message in ["Could not acquire lock", "Retrying router rollback"]:
                      primary.wait_until_succeeds(f"{rollback_log} | grep -F '{message}'", timeout=timeout)
                  primary.wait_until_succeeds(f"test /run/current-system -ef {previous}", timeout=timeout)
                  primary.wait_until_succeeds(
                      "! systemctl is-active --quiet router-rollback.timer router-rollback.service",
                      timeout=timeout,
                  )
                  client.wait_until_succeeds(ssh, timeout=timeout)
                  preferred(primary, "fiber")
                  translated("fiber")

              with subtest("confirm a same-mode trial for this boot only"):
                  target = "/run/booted-system/specialisation/confirmed"
                  external_dns("trial", "fiber", "edge-west")
                  primary.succeed(f"router-trial start {target} 60")
                  client.wait_until_succeeds(ssh, timeout=timeout)
                  client.wait_until_succeeds(
                      f"dig +tries=1 +time=2 @{gateway} trial.wan.example.org. A | grep -F 'status: NXDOMAIN'",
                      timeout=timeout,
                  )
                  translated("fiber")
                  primary.fail(f"router-trial confirm --persist {previous}")
                  primary.succeed(
                      "systemctl is-active --quiet router-rollback.timer",
                      "router-trial confirm",
                      f"test /run/current-system -ef {target}",
                      f"test /run/booted-system -ef {previous}",
                  )
                  primary.fail("systemctl is-active --quiet router-rollback.timer")

              with subtest("persist the exact confirmed closure in the guest system profile"):
                  # Direct-boot test VMs may have no initial system profile.
                  # Check its generation, not a reboot through a boot loader.
                  profile = "/nix/var/nix/profiles/system"
                  canonical = primary.succeed(f"readlink -e {target}").strip()
                  assert canonical != previous
                  primary.succeed(
                      f"test -e {profile} || test -L {profile} || nix-env -p {profile} --set {previous}",
                      f"test {profile} -ef {previous}",
                      f"router-trial start {target} 60",
                      f"test {profile} -ef {previous}",
                      f"test /run/current-system -ef {canonical}",
                      "systemctl is-active --quiet router-rollback.timer",
                  )
                  translated("fiber")
                  primary.succeed(
                      f"router-trial confirm --persist {canonical}",
                      f"test {profile} -ef {canonical}",
                      f"test /run/current-system -ef {canonical}",
                  )
                  primary.fail("systemctl is-active --quiet router-rollback.timer router-rollback.service")
                  translated("fiber")
            ''
          else
            ""
        );
    };
in
{
  router-preflight = import ./preflight.nix { inherit pkgs host; };
  router-solo = test { };
  router-pair = test { pair = true; };
  router-inspection = test { inspection = true; };
  router-deployment = import ./deployment.nix {
    inherit pkgs;
    r = host.my.router;
    sshPorts = host.services.openssh.ports;
  };
}
