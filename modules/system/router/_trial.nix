{ config, pkgs, ... }:
let
  r = config.my.router;
  mode = if r.mode == "ha" then "paired" else "standalone";
  identity = "${r.node} ${mode}";
  state = "/run/router-trial";
  rollback = pkgs.writeShellScript "router-rollback" ''
    set -eu
    ${pkgs.coreutils}/bin/rm -f ${state}
    # switch-to-configuration uses a nonblocking lock. A timeout in the
    # middle of a slow activation must not consume our only recovery attempt.
    until "$1/bin/switch-to-configuration" test && [[ /run/current-system -ef "$1" ]]; do
      if (( SECONDS >= 180 )); then
        echo "Router rollback failed; recover through the local console" >&2
        exit 1
      fi
      echo "Retrying router rollback" >&2
      ${pkgs.coreutils}/bin/sleep 3
    done
  '';
in
{
  environment.etc."router-identity".text = "${identity}\n";
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "router-trial" ''
      set -euo pipefail
      export PATH=${pkgs.systemd}/bin:${pkgs.coreutils}/bin
      [[ $EUID = 0 ]] || { echo "Run as root" >&2; exit 1; }
      # Serialize administrators, never the deadline: rollback must still
      # attempt recovery during a slow or interrupted activation.
      exec 9>/run/router-trial.lock
      ${pkgs.util-linux}/bin/flock -n 9 || { echo "Router trial busy" >&2; exit 1; }
      profile=/nix/var/nix/profiles/system
      usage() {
        echo "Usage: router-trial start SYSTEM [SECONDS] | router-trial confirm [--persist STORE_PATH]" >&2
        exit 2
      }
      same_router() {
        [[ "$(cat "$1/etc/router-identity")" == "${identity}" ]] ||
          { echo "Refusing a trial across routers or HA modes" >&2; exit 1; }
      }
      pending_id() {
        # A timer that already fired stays active until its service exits.
        local id
        id=$(systemctl show -p InvocationID --value router-rollback.timer) || return 1
        [[ $id =~ ^[0-9a-f]{32}$ ]] || return 1
        [[ "$(systemctl show -p SubState --value router-rollback.timer)" == waiting ]] || return 1
        printf '%s\n' "$id"
      }
      set_profile() {
        ${config.nix.package}/bin/nix-env --profile "$profile" --set "$1" &&
          [[ "$profile" -ef "$1" ]]
      }
      same_router /run/current-system
      case "''${1:-}" in
        start)
          [[ $# == 2 || $# == 3 ]] || usage
          # A test switch leaves the known-good boot generation untouched.
          # This local deadline survives losing SSH, routes and DNS.
          good=$(readlink -e /run/current-system)
          target=$(readlink -e -- "$2")
          seconds=''${3-180}
          [[ "$target" =~ ^/nix/store/[a-z0-9]{32}-[^/]+$ && -x "$target/bin/switch-to-configuration" ]]
          [[ "$seconds" =~ ^[1-9][0-9]{1,3}$ && "$seconds" -le 1800 ]] || usage
          same_router "$target"
          previous=$(readlink -e "$profile" || echo none)
          ! systemctl is-active --quiet router-rollback.service || exit 1
          systemd-run --unit=router-rollback --on-active="''${seconds}s" \
            --timer-property=AccuracySec=1s --timer-property=RemainAfterElapse=no \
            ${rollback} "$good"
          id=$(pending_id)
          "$target/bin/switch-to-configuration" test
          [[ /run/current-system -ef "$target" ]]
          [[ "$(pending_id)" == "$id" ]]
          # Only a successful test of this closure under this timer can be confirmed.
          (umask 077; printf '%s %s %s\n' "$id" "$target" "$previous" > ${state})
          echo "Verify a new management login, DNS and forwarded traffic."
          echo "Then run router-trial confirm (this boot) or router-trial confirm --persist $target"
          ;;
        confirm)
          [[ $# == 1 || ( $# == 3 && $2 == --persist ) ]] || usage
          read -r id target previous < ${state}
          [[ /run/current-system -ef "$target" ]]
          same_router "$target"
          if [[ $# == 3 ]]; then
            # Require the immutable path printed by start, not a mutable
            # out-link or whichever closure happens to be current now.
            [[ "$3" == "$target" && "$previous" != none && "$profile" -ef "$previous" ]] ||
              { echo "Wrong trial target or changed boot profile" >&2; exit 1; }
            same_router "$previous"
          fi
          [[ -n "$id" && "$(pending_id)" == "$id" ]]
          systemctl stop router-rollback.timer
          ! systemctl is-active --quiet router-rollback.service || exit 1
          [[ -f ${state} && /run/current-system -ef "$target" ]]
          rm ${state}
          if [[ $# == 1 ]]; then
            echo "Trial accepted for this boot only."
            exit 0
          fi
          # Confirmation has accepted the running system. Only install its
          # boot entry; never run another live switch or rebuild from HEAD.
          [[ "$profile" -ef "$previous" ]]
          if ! set_profile "$target" || ! "$target/bin/switch-to-configuration" boot; then
            echo "Could not persist trial; restoring the previous boot configuration" >&2
            set_profile "$previous" && "$previous/bin/switch-to-configuration" boot ||
              echo "Boot recovery failed; check the local console before rebooting" >&2
            exit 1
          fi
          echo "Persisted $target for future boots."
          ;;
        *) usage ;;
      esac
    '')
  ];
}
