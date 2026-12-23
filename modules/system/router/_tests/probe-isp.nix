{ pkgs, ... }:
{
  environment.systemPackages = [ pkgs.nftables ];
  # Stand in for both public resolvers inside the isolated shared-WAN VM.
  services.unbound = {
    enable = true;
    enableRootTrustAnchor = false;
    settings.server = {
      # Bind the aliases explicitly: a wildcard UDP socket can reply from
      # the gateway address instead of the resolver that was queried.
      interface = [
        "1.1.1.1"
        "9.9.9.9"
      ];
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
        "one"
        "two"
        "ads"
        "track"
        "img.track"
        "safe"
        "img.safe"
      ];
    };
  };
}
