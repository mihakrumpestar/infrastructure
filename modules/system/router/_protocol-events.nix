{ runCommand, suricata }:
# Use the signatures shipped with the same pinned engine that validates them.
runCommand "router-protocol-events.rules" { } ''
  cd ${suricata}/share/suricata/rules
  cat {dns,http,http2,tls,ssh,app-layer}-events.rules > "$out"
''
