pkgs: port:
let
  # socat forks once per connection and leaves stderr connected to the journal.
  respond = pkgs.writeShellScript "router-test-response" ''
    read -r method path version || exit 0
    printf '%s %s %s\n' "$method" "$path" "''${version%$'\r'}" >&2
    while IFS= read -r header && [[ $header != $'\r' ]]; do :; done
    printf 'HTTP/1.0 200 OK\r\nConnection: close\r\n\r\n%s\n' "$SOCAT_PEERADDR"
    if [[ $path == /hold ]]; then
      # The server must send first after takeover: the client cannot recreate
      # a missing NAT mapping by sending a new request.
      while [[ ! -e /run/resume ]]; do ${pkgs.coreutils}/bin/sleep 0.1; done
      printf 'resumed\n'
    fi
  '';
in
{
  wantedBy = [ "multi-user.target" ];
  serviceConfig.ExecStart = "${pkgs.socat}/bin/socat TCP4-LISTEN:${toString port},reuseaddr,fork EXEC:${respond}";
}
