{ pkgs, host }:
let
  checks = import ../../../../lib/router/tests { inherit pkgs host; };
in
checks
// {
  router-preflight =
    assert import ./preflight.nix { inherit pkgs host; };
    checks.router-preflight;
}
