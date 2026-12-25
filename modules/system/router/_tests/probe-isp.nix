{ r, tls }:
{ pkgs, lib, ... }:
{
  environment.systemPackages = [ pkgs.nftables ];
  # The test switches the leaf certificate while keeping the same CA and key.
  systemd.services.unbound.preStart = ''
    test -e /var/lib/unbound/server.pem || ln -s ${tls}/server.pem /var/lib/unbound/server.pem
  '';
  # Probe targets need not be recursive resolvers. Keep the two sets
  # independent, even when some addresses happen to be in both.
  services.unbound = {
    enable = true;
    enableRootTrustAnchor = false;
    settings.server = {
      # Bind the aliases explicitly: a wildcard UDP socket can reply from
      # the gateway address instead of the resolver that was queried.
      interface = lib.unique (
        lib.concatMap (f: [
          f.address
          "${f.address}@853"
        ]) r.dnsForwarders
        ++ lib.optionals r.dnsProbes r.targets
      );
      tls-service-key = "${tls}/server.key";
      tls-service-pem = "/var/lib/unbound/server.pem";
      tls-port = 853;
      ip-freebind = true;
      access-control = [ "0.0.0.0/0 allow" ];
      do-ip6 = false;
      local-zone = [ ''"." refuse'' ];
      local-data = [
        ''". 60 IN SOA ns.test. admin.test. 1 60 60 60 60"''
        ''"web.apps.forward.example.org. 60 IN AAAA 2001:db8::53"''
        ''"web.apps.forward.example.org. 60 IN HTTPS 1 . alpn=h3 ipv4hint=192.0.2.53"''
        ''"web.apps.forward.example.org. 60 IN SVCB 1 . ipv4hint=192.0.2.53"''
      ]
      ++ map (label: ''"${label}.forward.example.org. 60 IN A 192.0.2.53"'') [
        "ads"
        "track"
        "img.track"
        "safe"
        "img.safe"
        "mismatch"
      ]
      ++ lib.imap1 (
        i: _: ''"resolver${toString i}.forward.example.org. 60 IN A 192.0.2.53"''
      ) r.dnsForwarders;
    };
  };
}
