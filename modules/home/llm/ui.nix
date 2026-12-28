{ inputs, sopsFile, ... }:
{
  home.llm-ui = {
    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        cfg = config.my.llm;
        opencode = config.programs.opencode.settings;
        host = cfg.opencodeServerHost;
        urlHost = if lib.hasInfix ":" host then "[${host}]" else host;
        opencodeUrl = "http://${urlHost}:${toString cfg.opencodeServerPort}";
        source = inputs.openchamber.packages.${pkgs.stdenv.hostPlatform.system};

        openchamberDataDir = "${config.home.homeDirectory}/.config/openchamber";

        # Load the upstream V2 plugin even before OpenChamber opens its runtime bridge.
        openchamberPlugin =
          pkgs.runCommand "openchamber-opencode-plugin"
            {
              nativeBuildInputs = [ pkgs.nodejs ];
            }
            ''
              mkdir -p "$out"
              # Keep the Nix sandbox's temporary directory out of tool descriptions.
              TMPDIR=/tmp node --input-type=module - \
                "${source.openchamber.core}/lib/openchamber/packages/web/build/server/lib/opencode/external-plugin-bridge.js" \
                ${lib.escapeShellArg openchamberDataDir} "$out" <<'JS'
              import { writeFileSync } from "node:fs";
              import { join } from "node:path";
              import { pathToFileURL } from "node:url";

              const [generator, dataDir, out] = process.argv.slice(2);
              const { EXTERNAL_BRIDGE_FILE_NAME, EXTERNAL_PLUGIN_ID, createExternalBridgePluginSource } =
                await import(pathToFileURL(generator));

              writeFileSync(join(out, "package.json"), JSON.stringify({
                name: EXTERNAL_PLUGIN_ID,
                version: "0.0.0",
                private: true,
                type: "module",
                exports: { ".": "./index.js" },
              }) + "\n");
              writeFileSync(join(out, "index.js"), createExternalBridgePluginSource(join(dataDir, EXTERNAL_BRIDGE_FILE_NAME)));
              JS
            '';

        # Switch System One providers here, not in the service or its template.
        systemOne = {
          url = "https://console.nace.ai/v1/systemone";
          model = "drex-latest";
          credentials = {
            sopsFile = sopsFile "krumpy-miha";
            key = "llm/openchamber_drex_api_key";
          };
        };
        systemOneTemplate = "openchamber-systemone-endpoint.json";

        settings = {
          useSystemTheme = false;
          themeId = "github-dark";
          themeVariant = "dark";
          darkThemeId = "github-dark";
          lightThemeId = "github-light";

          defaultModel = opencode.model;
          defaultVariant = opencode.providers.openai.settings.reasoningEffort;
          defaultAgent = opencode.default_agent;
          smallModelUseDefault = true; # Follow OpenCode's title agent.
          defaultFileViewerPreview = false;
          desktopMinimizeToTrayEnabled = true;

          chatRenderMode = "live";
          stickyUserHeader = false;
          collapsibleThinkingBlocks = true;
          wideChatLayoutEnabled = true;
          showSplitAssistantMessageActions = false;
          showReasoningTraces = true;
          expandReasoningWhileStreaming = true;
          usageDisplayMode = "usage";

          # Keep project context on the flat list and use OpenChamber's In work shelf.
          sidebarGrouping = "time";
          sidebarDetailedZoneRows = true;
          sidebarKeepPinnedInPlace = false;
          sidebarShowWorkSection = true;

          largeTextPasteBehavior = "inline-double-paste";
          allowPromptingSubagentSessions = true;
          attachmentSaveMode = "pasted-images";

          nativeNotificationsEnabled = true;
          notifyOnCompletion = true;
          notifyOnSubtasks = false;
          notifyOnError = false;
          notifyOnQuestion = true;
          showOpenCodeUpdateNotifications = false;

          inputSpellcheckEnabled = true;
          showDeletionDialog = true;
          autoDeleteEnabled = false;
          permissionDefaultMode = "auto";
          terminalShell = "zsh";
          weekStartPreference = "monday";
          timeFormatPreference = "24h";

          sessionGoalChecker = "classifier"; # Jev

          dictationEnabled = true;
          dictationAutoSend = true;
          sttProvider = "local";
          sttLocalModel = "parakeet-ultra-int8";
          desktopLocalPort = 4097;
        };

        # The app ignores fields in the wrong file. Split using the pinned registry.
        registry = builtins.fromJSON (
          builtins.readFile "${inputs.openchamber}/packages/web/server/lib/settings/settings-registry.json"
        );
        scopeOf =
          name:
          let
            scope = (registry.fields.${name} or { }).scope or null;
          in
          if scope == "instance" || scope == "profile" then
            scope
          else
            throw "openchamber: settings key '${name}' is not instance/profile scoped";
        byScope = lib.groupBy scopeOf (builtins.attrNames settings);
        overlayFor =
          scope:
          pkgs.writeText "openchamber-settings-${scope}-overlay.json" (
            builtins.toJSON (lib.getAttrs (byScope.${scope} or [ ]) settings) + "\n"
          );

        # OpenChamber writes these files itself, so merge the managed keys
        # rather than replacing its projects, windows, and other preferences.
        openchamberSettingsSync = pkgs.writeShellApplication {
          name = "openchamber-settings-sync";
          runtimeInputs = [
            pkgs.jq
            pkgs.coreutils
            pkgs.diffutils
          ];
          text = ''
            umask 077
            data_dir="''${OPENCHAMBER_DATA_DIR:-$HOME/.config/openchamber}"
            mkdir -p -- "$data_dir"
            now="$(date +%s%3N)"

            merge() {
              local scope="$1" file="$2" overlay="$3" initial="$4" tmp
              tmp="$(mktemp "$data_dir/.settings-sync.XXXXXX")"
              if ! {
                if [ -e "$file" ] || [ -L "$file" ]; then
                  cat -- "$file"
                else
                  printf '%s\n' "$initial"
                fi
              } | jq -es --arg scope "$scope" --slurpfile o "$overlay" --argjson now "$now" '
                if length == 1 and (.[0] | type) == "object" then .[0]
                else error("expected one settings object") end
                | if $scope == "instance" then . * $o[0]
                  elif .version != 1 or (.fields | type) != "object" then
                    error("expected a version-1 preferences document")
                  else
                    .fields |= reduce ($o[0] | to_entries[]) as $e (.;
                      (if (.[$e.key] | type) == "object" then .[$e.key] else {} end) as $prev
                      | .[$e.key] = {
                          value: $e.value,
                          updatedAt: (if $prev.value == $e.value then ($prev.updatedAt // $now) else $now end),
                        })
                  end
              ' > "$tmp" 2>/dev/null; then
                echo "openchamber-settings-sync: could not merge $file, leaving it unchanged" >&2
                rm -f -- "$tmp"
              elif cmp -s -- "$tmp" "$file"; then
                rm -f -- "$tmp"
              else
                mv -fT -- "$tmp" "$file"
              fi
            }

            merge instance "$data_dir/settings.json" "${overlayFor "instance"}" '{}'
            merge profile "$data_dir/preferences.json" "${overlayFor "profile"}" '{"version":1,"fields":{}}'
          '';
        };

        # The desktop's dictation addon needs this at dlopen time.
        sherpaLibPath = "${pkgs.stdenv.cc.cc.lib}/lib";
        openchamber = pkgs.symlinkJoin {
          name = "openchamber-local-wrapped";
          paths = [ source.openchamber ];
          nativeBuildInputs = [ pkgs.makeWrapper ];
          postBuild = ''
            wrapProgram "$out/bin/openchamber" \
              --prefix LD_LIBRARY_PATH : ${sherpaLibPath}
          '';
        };
        # OpenChamber 2.12.1 symlinks web/scripts into app. Bun resolves Vite
        # and Babel from the scripts' real path, outside app's dependency tree.
        desktopPackage = source.openchamber-desktop.overrideAttrs (old: {
          postPatch = (old.postPatch or "") + ''
            ln -s ../../app/packages/web/node_modules packages/web/node_modules
          '';
          # Upstream's bundle:main includes --bundle-web-server. Without it the
          # server inlines a second desktop token registry and rejects the UI (401).
          buildPhase =
            builtins.replaceStrings [ "bun ./scripts/bundle-main.mjs" ] [ "bun run bundle:main" ] old.buildPhase
            + ''
              grep -Fq './lib/client-auth/desktop-local-token.js' app/packages/web/build/server/bundle.js
            '';
        });
        openchamberDesktop = pkgs.symlinkJoin {
          name = "openchamber-desktop-local-wrapped";
          paths = [ desktopPackage ];
          nativeBuildInputs = [ pkgs.makeWrapper ];
          # Do not start a second OpenCode or prompt for SSH keys during background git checks.
          postBuild = ''
            wrapProgram "$out/bin/openchamber-desktop" \
              --prefix LD_LIBRARY_PATH : ${sherpaLibPath} \
              --set-default OPENCODE_SKIP_START true \
              --set-default OPENCODE_HOST ${lib.escapeShellArg opencodeUrl} \
              --set-default OPENCODE_SERVER_PASSWORD ${lib.escapeShellArg cfg.opencodeServerPassword} \
              --set-default GIT_SSH_COMMAND "ssh -o BatchMode=yes -o IdentityAgent=none -o ConnectTimeout=1"
          '';
        };

        # Link the SOPS-rendered endpoint without copying its key into app data.
        openchamberClassifier = pkgs.writeShellApplication {
          name = "openchamber-classifier";
          runtimeInputs = [
            pkgs.jq
            pkgs.coreutils
            pkgs.diffutils
          ];
          text = ''
            umask 077
            data_dir="''${OPENCHAMBER_DATA_DIR:-$HOME/.config/openchamber}"
            mkdir -p -- "$data_dir"
            endpoint_file="''${OPENCHAMBER_SYSTEMONE_ENDPOINT_FILE:-}"

            link_endpoint() {
              local target="$data_dir/classifier-endpoint.json"
              jq -es 'length == 1 and (.[0] | .version == 1 and (.endpoint |
                (.url | type == "string" and length > 0) and
                (.model | type == "string" and length > 0) and
                (.key | type == "string" and length <= 4000 and test("^[^[:space:]]+$"))
              ))' "$endpoint_file" >/dev/null 2>&1 || return 1
              if [ "$(readlink -- "$target" 2>/dev/null || true)" != "$endpoint_file" ]; then
                ln -sfnT --backup=numbered -- "$endpoint_file" "$target"
              fi
            }

            source=off
            if [ -n "$endpoint_file" ] && link_endpoint; then
              source=custom
            else
              echo "openchamber-classifier: cannot load System One endpoint; leaving the classifier off" >&2
            fi

            tmp="$(mktemp "$data_dir/.classifier.XXXXXX")"
            trap 'rm -f -- "$tmp"' EXIT
            jq -n --arg source "$source" '{version: 1, source: $source}' > "$tmp"
            if ! cmp -s -- "$tmp" "$data_dir/classification.json"; then
              mv -fT -- "$tmp" "$data_dir/classification.json"
            fi
          '';
        };
      in
      {
        home.packages = [
          openchamber
          openchamberDesktop
        ];

        programs.opencode.settings.plugins = lib.mkAfter [ "${openchamberPlugin}" ];

        sops = {
          secrets.openchamber_systemone_api_key = systemOne.credentials;

          templates.${systemOneTemplate}.content = builtins.toJSON {
            version = 1;
            endpoint = {
              inherit (systemOne) url model;
              key = config.sops.placeholder.openchamber_systemone_api_key;
            };
          };
        };

        home.activation.openchamberSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${openchamberSettingsSync}/bin/openchamber-settings-sync
        '';

        systemd.user.services.openchamber-classifier = {
          Unit = {
            Description = "Configure OpenChamber's permission classifier";
            After = [ "sops-nix.service" ];
            Wants = [ "sops-nix.service" ];
            PartOf = [ "sops-nix.service" ];
          };
          Service = {
            Type = "oneshot";
            RemainAfterExit = true;
            Environment = [
              "OPENCHAMBER_SYSTEMONE_ENDPOINT_FILE=${config.sops.templates.${systemOneTemplate}.path}"
            ];
            UMask = "0077";
            ExecStart = "${openchamberClassifier}/bin/openchamber-classifier";
          };
          Install.WantedBy = [ "default.target" ];
        };
      };
  };
}
