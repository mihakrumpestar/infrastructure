{
  pair ? false,
}:
let
  uplink = prefix: table: priority: {
    inherit table priority;
    subnet = "${prefix}.0/24";
    gateway = "${prefix}.1";
    vip = "${prefix}.10";
    addresses = {
      edge-west = "${prefix}.11";
      edge-east = "${prefix}.12";
    };
  };
  segment = number: {
    subnet = "10.77.${number}.0/24";
    addresses = {
      edge-west = "10.77.${number}.2";
      edge-east = "10.77.${number}.3";
    };
  };
in
{
  mode = if pair then "ha" else "standalone";
  ha =
    if pair then
      {
        primary = "edge-west";
        standby = "edge-east";
        virtualRouterId = 78;
        primaryPriority = 175;
        standbyPriority = 115;
      }
    else
      null;
  localDomain = "lab.test";
  dnsForwarders = [
    {
      address = "203.0.113.80";
      tlsName = "resolver.example.org";
    }
  ];
  uplinks = {
    # Marks deliberately differ from production and are not preference order.
    fiber = uplink "192.0.2" 47 10 // {
      interface = "eth1";
      sqm =
        if pair then
          {
            downloadKbit = 50000;
            uploadKbit = 20000;
          }
        else
          null;
    };
    lte = uplink "198.51.100" 23 20 // {
      interface = "eth3";
    };
  };
  targets = [
    "203.0.113.8"
    "203.0.113.9"
  ];
  recoverySeconds = 8;
  failureRounds = 2;

  zones = {
    home = segment "1" // {
      interface = "eth2";
      vlan = null;
      vip = "10.77.1.1";
      management = true;
      internet = true;
      dhcp = {
        subnetId = 1;
        start = "10.77.1.100";
        end = "10.77.1.199";
        reservations = [
          {
            mac = "02:00:00:77:01:50";
            ip = "10.77.1.50";
            hostname = "printer";
          }
        ];
      };
    };
  }
  // (
    if pair then
      {
        iot = segment "20" // {
          parent = "eth2";
          interface = "eth2.20";
          vlan = 20;
          vip = "10.77.20.1";
          management = false;
          internet = false;
          dhcp = null;
        };
      }
    else
      {
        isolated = segment "30" // {
          interface = "eth4";
          vip = "10.77.30.1";
          dhcp = {
            subnetId = 27;
            leaseSeconds = 600;
            start = "10.77.30.100";
            end = "10.77.30.199";
          };
        };
      }
  );

  sync =
    if pair then
      segment "99"
      // {
        parent = "eth2";
        interface = "eth2.99";
        vlan = 99;
      }
    else
      null;

  blockedDomains = [ "blocked.test" ];
  inspection = "off";
  rulesFile = null;
  inspectSids = [ ];
}
