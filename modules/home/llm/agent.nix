# Other tested harneses:
# - https://github.com/monotykamary/deepseek-harness: too many tool call failures, not that Nix friendly for plugin management
#
# Many of them can be found at https://github.com/numtide/llm-agents.nix
{ inputs, ... }:
let
  mattpocockSkillsDir = inputs.mattpocock-skills;

  # Recursively discover all files in a directory and map them to a config prefix
  discoverFiles =
    prefix: dir:
    let
      go =
        path: rel:
        let
          entries = builtins.readDir path;
          process =
            name: type: acc:
            if type == "regular" then
              acc // { "${prefix}/${rel}${name}".source = path + "/${name}"; }
            else if type == "directory" then
              acc // go (path + "/${name}") "${rel}${name}/"
            else
              acc;
        in
        builtins.foldl' (acc: name: process name entries.${name} acc) { } (builtins.attrNames entries);
    in
    go dir "";

  mattpocockSkillConfigs =
    discoverFiles "opencode/skills" (mattpocockSkillsDir + "/skills/engineering")
    // discoverFiles "opencode/skills" (mattpocockSkillsDir + "/skills/productivity");

  # Upstream marks several skills user-invocable-only with
  # `disable-model-invocation: true`, which OpenCode maps to autoinvoke:false and
  # hides from the model. Strip it from every SKILL.md so the agent can start any
  # skill, for local and upstream skills alike.
  stripModelInvocationFlag =
    configs:
    builtins.mapAttrs (
      name: value:
      if builtins.match "opencode/skills/[^/]+/SKILL\\.md" name != null then
        {
          text =
            builtins.replaceStrings
              [ "disable-model-invocation: true\r\n" "disable-model-invocation: true\n" ]
              [ "" "" ]
              (builtins.readFile value.source);
        }
      else
        value
    ) configs;

  # In-repo skills (modules/home/llm/skills/<name>/*), same layout as upstream
  localSkillConfigs = discoverFiles "opencode/skills" ./skills;

  # cdp skill (browser-harness-js: SKILL.md + sdk/) from the upstream repo
  cdpSkillConfigs = discoverFiles "opencode/skills/cdp" inputs.browser-harness-js;

  # archify skill: interactive explorable diagrams (SKILL.md + bin/, schemas/,
  # examples/, references/, ...). The skill package lives in the repo's
  # archify/ subdirectory; node comes from the IDE home packages.
  archifySkillConfigs = discoverFiles "opencode/skills/archify" (inputs.archify + "/archify");

  # uiautomator2 skill: Android device automation through u2cli, from upstream
  # master (the uvx wrapper below pulls the CLI unpinned too).
  uiautomator2SkillConfigs = discoverFiles "opencode/skills/uiautomator2" (
    inputs.uiautomator2 + "/skills/uiautomator2"
  );

  # security-audit skill: six-phase vulnerability audit workflow (SKILL.md,
  # attack-class references, report schema, zero-dependency .cjs validators)
  securityAuditSkillConfigs = discoverFiles "opencode/skills/security-audit" (
    inputs.security-audit-skill + "/skills/security-audit"
  );

  # Opencode plugin pins (single source of truth) for the v2 `plugins` config
  # key. hash = null -> exact npm spec (cached under ~/.cache/opencode/npm);
  # hash set -> hermetic store path. See lib/opencode-plugins (flake input).
  # Update: task update-opencode-plugins
  opencodePluginPins = {
    # Native context compression: https://github.com/ranxianglei/billion-context
    billion-context = {
      version = "0.1.219";
      hash = null;
    };

    # Safety gate: blocks destructive commands and secret access
    cc-safety-net = {
      version = "2.12.7";
      hash = "sha256-UQbPalLBniFREVxy2BxBBZxJzlhcuF8U9UjGt0bIH+8=";
    };

    # 7-agent orchestration suite (orchestrator, council, etc.)
    oh-my-opencode-slim = {
      version = "3.0.11";
      hash = null;
    };

    # Image generation via Codex browser (legacy) or Codex device code (legacy).
    # The Sign in with ChatGPT option uses token sharing, which does not support image generation.
    # https://github.com/yuji-hatakeyama/opencode-gpt-imagegen
    opencode-gpt-imagegen = {
      version = "1.2.7";
      hash = null;
    };
  };
in
{
  home.llm-agent = {
    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        opencodeSkillsTree = "${config.xdg.configHome}/opencode/skills/**";
        defaultModel = "openai/gpt-6.3-astra";
        defaultVariant = "medium";

        opencodeEnv = {
          OPENCODE_SERVER_PASSWORD = config.my.llm.opencodeServerPassword;
          BILLION_CONTEXT_NODE = "${pkgs.nodejs}/bin/node";
          # Only the plugin pin updater should change the cached version.
          ACP_AUTO_UPDATE = "0";
          BILI_ADVISORY_CHECK = "0"; # Advisories can force an in-place update.
        };

        imageUpscale = pkgs.writeShellApplication {
          name = "image-upscale";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.imagemagick
            pkgs.realesrgan-ncnn-vulkan
          ];
          text = ''
            usage() {
              echo "Usage: image-upscale INPUT OUTPUT.png [WIDTHxHEIGHT] [general|anime]"
              echo "Default: 3840x2160, general model. Center crops without stretching."
            }
            fail() {
              printf '%s\n' "$*" >&2
              exit 1
            }

            if [[ ''${1:-} == --help ]]; then usage; exit 0; fi
            if (( $# < 2 || $# > 4 )); then usage >&2; exit 2; fi
            input=$1
            output=$2
            size=''${3:-3840x2160}
            case ''${4:-general} in
              general) model=realesrgan-x4plus ;;
              anime) model=realesrgan-x4plus-anime ;;
              *) fail "Model must be general or anime." ;;
            esac

            [[ -f "$input" && -r "$input" ]] || fail "Input must be a readable image file: $input"
            [[ "$output" == *.png ]] || fail "Output must end in .png."
            [[ ! -e "$output" && ! -L "$output" ]] || fail "Output already exists: $output"
            [[ "$size" =~ ^[1-9][0-9]*x[1-9][0-9]*$ ]] || fail "Size must be WIDTHxHEIGHT."

            outputDir=$(realpath -- "$(dirname -- "$output")")
            work=$(mktemp -d -- "$outputDir/.image-upscale.XXXXXXXX")
            trap 'rm -rf -- "$work"' EXIT

            realesrgan-ncnn-vulkan -i "$input" -o "$work/upscaled.png" -n "$model" -s 4
            magick "$work/upscaled.png" -filter Lanczos -resize "$size^" \
              -gravity center -background none -extent "$size" "$work/result.png"
            ln -T -- "$work/result.png" "$output"
            printf 'Saved %s (%s)\n' "$output" "$size"
          '';
        };

        context7Broker = pkgs.callPackage "${inputs.context7-account-broker}/nix/package.nix" { };

        # Use the same CLI for pairing and MCP without running the config-writing installer.
        browse = pkgs.stdenvNoCC.mkDerivation rec {
          pname = "opencode-browse";
          version = "0.5.4";
          src = pkgs.fetchurl {
            url = "https://registry.npmjs.org/@opencode/browse-linux-x64/-/browse-linux-x64-${version}.tgz";
            hash = "sha512-J1FRT6aD55DBKUJqSYs1O6+M14esgQ0Q52EkGMfl2f4189VO8vWtXThls3URQSsakYllVPOsqhIlucd/Fd3tlQ==";
          };
          nativeBuildInputs = [ pkgs.autoPatchelfHook ];
          installPhase = ''
            install -Dm755 bin/browse "$out/bin/browse"
          '';
          meta = {
            mainProgram = "browse";
            platforms = [ "x86_64-linux" ];
          };
        };

        anymd = pkgs.writeShellApplication {
          name = "anymd";
          runtimeInputs = [ pkgs.bun ];
          text = ''
            exec bunx @sylphx/anymd "$@"
          '';
        };

        # Android device automation for agents (uiautomator2 skill drives it).
        # uvx resolves the wheel on first use into ~/.cache/uv; --python keeps
        # it on nixpkgs' interpreter instead of downloading one. coreutils
        # serves uv's generated shim; the auto-started u2cli server inherits
        # this PATH, which is how it finds adb.
        u2cli = pkgs.writeShellApplication {
          name = "u2cli";
          runtimeInputs = [
            pkgs.uv
            pkgs.python3
            pkgs.android-tools
            pkgs.coreutils
          ];
          text = ''
            exec uvx --python ${pkgs.python3}/bin/python3 --from uiautomator2 u2cli "$@"
          '';
        };
      in
      {
        options.my.llm.opencodeServerHost = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "127.0.0.1";
          description = "OpenCode listen address, also used by OpenChamber to connect. Use a concrete address, without brackets for IPv6.";
        };

        options.my.llm.opencodeServerPort = lib.mkOption {
          type = lib.types.ints.between 1 65535;
          default = 4096;
          description = "OpenCode server port used by OpenChamber.";
        };

        options.my.llm.opencodeServerPassword = lib.mkOption {
          type = lib.types.str;
          default = "localhost";
          description = "Password shared by the OpenCode server and its clients (v2 serve always requires Basic auth).";
        };

        config = {
          # OpenChamber manages its own theme.
          stylix.targets.opencode.enable = false;

          programs.opencode = {
            enable = true;
            # Match the OpenCode release OpenChamber expects.
            package = inputs.openchamber.packages.${pkgs.stdenv.hostPlatform.system}.opencode-cli;

            # ~/.config/opencode/opencode.json
            settings = {
              update = "disable";
              default_agent = "orchestrator";
              model = defaultModel;
              # OpenChamber also uses the title agent for background text generation.
              agents.title.model = "${defaultModel}#${defaultVariant}";
              websearch = false; # Using our own via MCP

              compaction = {
                auto = false; # Avoid double compression with billion-context.
                keep.tokens = 24000; # Summary + this many tokens from before
                buffer = "5%"; # This is: 100% - buffer = compact treshold
              };
              # Keep low number due to how OpenAI reports 272K input tokes for short context pricing,
              # while the model actually supports upto 1M, so it compacts less often.
              # Note that MiniMax or DS usually need to compact at about 400K-500K context as they have a higher
              # chance to break over longer context.

              # Provider configuration
              # Docs: https://opencode.ai/config.json
              # Models reference: https://models.dev/api.json
              # When looking to add a provider using the env, check the toml config in
              # https://github.com/anomalyco/models.dev/tree/dev/providers for the specific env var used
              # OpenCode drops the variant from the root model selector.
              providers.openai.settings.reasoningEffort = defaultVariant;

              # https://open-design.ai/help/cloud-api/
              providers.open-design = {
                name = "OpenDesign";
                package = "@opencode/ai/providers/openai-compatible";
                settings.baseURL = "https://amr-link.open-design.ai/v1";
                compatibility.maxTokensField = "max_tokens";
                models =
                  let
                    window = 1000000;
                    mkModel = name: output: {
                      inherit name;
                      limit = {
                        context = window;
                        input = window;
                        inherit output;
                      };
                    };
                  in
                  {
                    "minimax-m4" = mkModel "MiniMax M4" 32000 // {
                      settings.reasoningEffort = "max";
                    };
                    "glm-5.4" = mkModel "GLM-5.4" 131072 // {
                      settings.reasoningEffort = "high";
                    };
                    "deepseek-v4.1-flash" = mkModel "DeepSeek V4.1 Flash" 256000 // {
                      settings.reasoningEffort = "max";
                    };
                  };
              };

              # Use with: `use the <tool_name> tool`
              # Debug: opencode mcp list
              # Note: keep some disabled if not used as they add multiple 1000s tokens to context
              mcp.servers = {
                keenable = {
                  type = "remote";
                  url = "https://api.keenable.ai/mcp";
                  # Keenable omits the required resultType in its tools/list response.
                  protocol = "legacy";
                  headers."X-API-Key" = "{env:KEENABLE_API_KEY}";
                };
                # Public remote MCP
                gh_grep = {
                  type = "remote";
                  url = "https://mcp.grep.app";
                };

                # Dedicated MCP token, separate from Nix flake and gh credentials.
                #github = {
                #  type = "remote";
                #  url = "https://api.githubcopilot.com/mcp/";
                #  oauth = false;
                #  headers.Authorization = "Bearer {env:GITHUB_MCP_TOKEN}";
                #};

                # X/Twitter reads: search, profiles, timelines, lists, communities.
                tweetapi = {
                  type = "remote";
                  url = "https://mcp.tweetapi.com/mcp";
                };

                # Marketplace data
                apish = {
                  type = "remote";
                  url = "https://mcp.api.sh/mcp";
                };

                agentapigate = {
                  type = "remote";
                  url = "https://mcp.agentapigate.ai/mcp/commerce";
                  oauth = false;
                  headers.Authorization = "Bearer {env:AGENTAPIGATE_API_KEY}";
                };

                openrouter = {
                  type = "remote";
                  url = "https://mcp.openrouter.ai/mcp";
                };

                # NetBird Cloud management. Choose read-only or write access in /mcps at sign-in.
                netbird = {
                  type = "remote";
                  url = "https://api.netbird.io/api/mcp";
                };

                # Local MCPs
                browse = {
                  type = "local";
                  command = [
                    (lib.getExe browse)
                    "mcp"
                  ];
                };
                context7 = {
                  type = "local";
                  command = [
                    (lib.getExe context7Broker)
                    "mcp"
                  ];
                  timeout.execution = 30000;
                };
                godoc = {
                  type = "local";
                  command = [
                    "${pkgs.go}/bin/go"
                    "run"
                    "github.com/mrjoshuak/godoc-mcp@latest"
                  ];
                  environment.CGO_ENABLED = "0";
                };
                nixos = {
                  type = "local";
                  command = [
                    "${pkgs.nix}/bin/nix"
                    "run"
                    "github:utensils/mcp-nixos"
                    "--"
                  ];
                };
                anymd = {
                  type = "local";
                  command = [ "${anymd}/bin/anymd" ];
                };
                # Code intelligence: per-project tree-sitter knowledge graph
                # (index in ~/.cache/codebase-memory-mcp; auto_index enforced by
                # the activation entry below). Query with search_graph/
                # trace_path/get_architecture instead of grep.
                "codebase-memory-mcp" = {
                  type = "local";
                  command = [ "${pkgs.codebase-memory-mcp}/bin/codebase-memory-mcp" ];
                };

                # Waiting for https://github.com/langflow-ai/openrag/issues/981#issuecomment-3947831540
                # Being implemented in https://github.com/langflow-ai/openrag/pull/2063
                # openrag = {
                #   type = "local";
                #   command = [ "uvx" "openrag-mcp" ];
                #   environment = {
                #     OPENRAG_URL = "https://your-openrag-instance.com";
                #     OPENRAG_API_KEY = "orag_your_api_key_here";
                #   };
                # };

                # Above one or docs-mcp for document search
              };

              # Ordered ruleset, last match wins
              permissions = [
                {
                  action = "external_directory";
                  resource = "/tmp/**";
                  effect = "allow";
                }
                {
                  action = "external_directory";
                  resource = "~/Projects/**";
                  effect = "allow";
                }
                {
                  action = "external_directory";
                  resource = "~/go/**";
                  effect = "allow";
                }
                {
                  action = "external_directory";
                  resource = "/nix/store/**";
                  effect = "allow";
                }
                {
                  action = "external_directory";
                  resource = opencodeSkillsTree;
                  effect = "allow";
                }
                {
                  action = "edit";
                  resource = "/tmp/**";
                  effect = "allow";
                }
                {
                  action = "edit";
                  resource = "~/Projects/**";
                  effect = "ask";
                }
                {
                  action = "edit";
                  resource = "~/go/**";
                  effect = "deny";
                }
                # The external-directory grant also applies to edits, so keep their prompt.
                {
                  action = "edit";
                  resource = opencodeSkillsTree;
                  effect = "ask";
                }
              ];

              /*
                tool_output = {
                  max_lines = 5000;
                  max_bytes = 1024000;
                };
              */
              plugins = inputs.opencode-plugins.lib.entries {
                inherit pkgs;
                pins = opencodePluginPins;
              };

              commands.upscale-image = {
                description = "Upscale an image locally to the target resolution (4K by default)";
                template = ''
                  Use the shell to run `${imageUpscale}/bin/image-upscale INPUT OUTPUT.png [WIDTHxHEIGHT] [general|anime]`.
                  Arguments: $ARGUMENTS

                  If no output path is supplied, use a new PNG beside the input with an `-upscaled` suffix.
                  Use the default 3840x2160 unless the user supplies a size. Report the saved path and dimensions.
                '';
              };
            };

            # ~/.config/opencode/AGENTS.md
            context = ./AGENTS.md;

            # Web service (creates opencode-web.service)
            # Attach: opencode --server http://localhost:4096
            web = {
              enable = true;
              # MCP credentials for the service.
              environmentFile = config.sops.secrets.llm_agent_env.path;
              extraArgs = [
                "--hostname"
                config.my.llm.opencodeServerHost
                "--port"
                (toString config.my.llm.opencodeServerPort)
              ];
            };
          };

          systemd.user.services.opencode-web.Unit = {
            Wants = [ "sops-nix.service" ];
            After = [ "sops-nix.service" ];
          };

          # The service does not inherit the CLI's login environment.
          systemd.user.services.opencode-web.Service.Environment = lib.mapAttrsToList (
            name: value: "${name}=${value}"
          ) opencodeEnv;
          home.sessionVariables = opencodeEnv;

          # Even config get starts CLI coordination. Probe the v0.12.1 schema
          # directly, leaving initialization and all repairs to the CLI.
          home.activation.codebaseMemoryMcpSettings =
            lib.hm.dag.entryAfter
              [
                "writeBoundary"
              ]
              ''
                # immutable prevents SQLite creating sidecars even in WAL mode.
                # Don't bypass locking if a journal could contain pending changes.
                if ! cbmAutoIndex=$(
                  CDPATH= cd -P -- "''${CBM_CACHE_DIR:-$HOME/.cache/codebase-memory-mcp}" 2>/dev/null &&
                    [[ -f _config.db && ! -e _config.db-journal && ! -e _config.db-wal ]] &&
                    ${pkgs.sqlite}/bin/sqlite3 -noinit -readonly 'file:_config.db?immutable=1' \
                      "SELECT value FROM config WHERE key='auto_index' AND value='true'" 2>/dev/null
                ) || [[ $cbmAutoIndex != true ]]; then
                  run ${pkgs.codebase-memory-mcp}/bin/codebase-memory-mcp config set auto_index true \
                    || echo "codebase-memory-mcp-settings: could not enable auto_index" >&2
                fi
              '';

          home.packages = [
            imageUpscale

            # Pair the Chromium extension once with `browse pair`.
            browse

            # Inspect the SOPS-managed pool offline with `context7-account-broker accounts list`.
            context7Broker

            # Document conversion CLI, same bunx package as the anymd MCP above.
            anymd

            # Android device automation CLI behind the uiautomator2 skill.
            u2cli

            # Code intelligence MCP server; on PATH for the CLI (index/config/
            # query). MCP entry lives in settings.mcp.servers above.
            pkgs.codebase-memory-mcp

            # Opencode plugin pin updater (lib/opencode-plugins)
            inputs.opencode-plugins.packages.${pkgs.stdenv.hostPlatform.system}.opencode-plugins-update

            (pkgs.writeShellApplication {
              name = "browser-harness-js";
              runtimeInputs = [
                pkgs.bun
                pkgs.curl
              ];
              text = ''
                exec "${inputs.browser-harness-js}/sdk/browser-harness-js" "$@"
              '';
              /*
                Usage:
                  browser-harness-js --status    # health: uptime, connected, sessionId
                  browser-harness-js --logs      # tail -f the REPL log
                  browser-harness-js --restart   # drop session state, fresh start
                  browser-harness-js --stop      # shut the REPL down
              */
            })
          ];

          # Skills: mattpocock (remote) + local (inline)
          # Local skills override remote skills on name collision
          xdg.configFile =
            stripModelInvocationFlag (
              mattpocockSkillConfigs
              // cdpSkillConfigs
              // archifySkillConfigs
              // securityAuditSkillConfigs
              // uiautomator2SkillConfigs
              // localSkillConfigs
            )
            // {
              "billion-context/billion-context.json".text = builtins.toJSON {
                # Batch more history per compression to invalidate the prompt cache less often.
                compress.nudgeGrowthTokens = 100000;
              };

              "opencode/oh-my-opencode-slim.jsonc".text = ''
                {
                  "$schema": "https://unpkg.com/oh-my-opencode-slim@latest/oh-my-opencode-slim.schema.json",
                  "preset": "gateway",
                  "autoUpdate": false,
                  // The plugin's built-in MCPs would overwrite the configured MCPs.
                  "multiplexer": {
                    "type": "none"
                  },
                  "presets": {
                    "gateway": {
                      "orchestrator": {
                        "model": "${defaultModel}",
                        "variant": "${defaultVariant}",
                        "skills": ["*"],
                        "mcps": ["*"]
                      },
                      // Subagents follow the primary session's model and variant.
                      "explorer": {
                        "inheritModelFrom": "session",
                        "skills": ["*"],
                        "mcps": ["*"]
                      },
                      "oracle": {
                        "inheritModelFrom": "session",
                        "skills": ["*"],
                        "mcps": ["*"]
                      },
                      "council": {
                        "inheritModelFrom": "session",
                        "skills": ["*"],
                        "mcps": ["*"]
                      },
                      "designer": {
                        "inheritModelFrom": "session",
                        "skills": ["*"],
                        "mcps": ["*"]
                      },
                      "fixer": {
                        "inheritModelFrom": "session",
                        "skills": ["*"],
                        "mcps": ["*"]
                      }
                    }
                  },
                  "council": {
                    "default_preset": "default",
                    "presets": {
                      "default": {
                        "alpha": {
                          "model": "${defaultModel}",
                          "variant": "${defaultVariant}",
                          "prompt": "Focus on correctness, bugs, and edge cases."
                        },
                        "beta": {
                          "model": "${defaultModel}",
                          "variant": "${defaultVariant}",
                          "prompt": "Focus on security, input validation, and data exposure."
                        },
                        "gamma": {
                          "model": "${defaultModel}",
                          "variant": "${defaultVariant}",
                          "prompt": "Focus on performance, maintainability, and design."
                        }
                      }
                    }
                  }
                }
              '';

              # A one-line prompt with no discovery logic, so it belongs in the
              # command registry (/continue) rather than in the skill registry.
              "opencode/commands/continue.md".text = ''
                ---
                description: >
                  Resume work after an interruption. Use when the conversation was cut off,
                  the model stopped mid-response, or the user says "continue", "go on",
                  "keep going", or invokes /continue.
                ---

                You were interrupted, please continue.
              '';
            };
        };
      };
  };
}
