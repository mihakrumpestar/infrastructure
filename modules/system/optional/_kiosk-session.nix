{
  pkgs,
  dashboard,
  host,
  gateway,
  policy,
}:
let
  # Match eDP before the wildcard, regardless of connector number or probe order.
  external = "output * enable position 0,0 scale 1.5";
  outputs =
    fallback: panel:
    pkgs.writeText "kiosk-${fallback}" ''
      profile external {
        output eDP-1 disable
        ${external}
      }
      profile ${fallback} {
        output eDP-1 ${panel}
      }
      profile external-only {
        ${external}
      }
      # Last so a wake (reload) selects the connected display.
      profile off {
        ...output * disable
      }
    '';

  recovery = pkgs.linkFarm "kiosk-recovery" {
    "manifest.json" = pkgs.writers.writeJSON "manifest.json" {
      manifest_version = 3;
      name = "Kiosk dashboard recovery";
      version = "1.0";
      homepage_url = dashboard;
      background.service_worker = "retry.js";
      host_permissions = [ "https://${host}/*" ];
      permissions = [
        "alarms"
        "webNavigation"
        "scripting"
      ];
    };
    "retry.js" = ../../../scripts/kiosk-recovery/retry.js;
  };
in
pkgs.writeShellApplication {
  name = "kiosk-session";
  runtimeInputs = with pkgs; [
    chromium
    glib.bin
    kanshi
    systemd
  ];
  text = ''
    test -r ${policy}
    login=org.freedesktop.login1
    manager=/org/freedesktop/login1
    config="$XDG_RUNTIME_DIR/kiosk-outputs"

    lidConfig() {
      if [[ $(busctl --system get-property "$login" "$manager" "$login.Manager" LidClosed) == "b true" ]]; then
        echo ${outputs "closed" "disable"}
      else
        echo ${outputs "internal" "enable position 0,0 scale 2"}
      fi
    }

    ln -sfn "$(lidConfig)" "$config"
    kanshi -c "$config" &
    # Also resync on logind restart. Change the fallback while off, but don't wake.
    LC_ALL=C gdbus monitor --system --dest "$login" --object-path "$manager" |
      while IFS= read -r event; do
        [[ $event == *"is owned by"* || $event == *LidClosed* ]] || continue
        next=$(lidConfig)
        [[ $config -ef $next ]] && continue
        ln -sfn "$next" "$config"
        if [[ $(kanshictl status) != *"profile: off"* ]]; then
          kanshictl reload
        fi
      done &

    # The gateway requires a browser-initiated navigation, not an extension redirect.
    chromium --kiosk --ozone-platform=wayland --no-first-run --force-dark-mode \
      --load-extension=${recovery} --user-data-dir="''${RUNTIME_DIRECTORY:?}" \
      --no-proxy-server --host-resolver-rules="MAP ${host} ${gateway}" \
      -- ${pkgs.lib.escapeShellArg dashboard} &

    # Children inherit Cage's lifetime pipe. Stop the survivors so Cage exits.
    trap 'kill $(jobs -p) 2>/dev/null || true; wait' EXIT
    wait -n
  '';
}
