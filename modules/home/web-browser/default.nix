{ inputs, ... }:
let
  helium = inputs.helium-browser;
  braveSearch = {
    short_name = "Brave Search";
    keyword = "@b";
    url = "https://search.brave.com/search?q={searchTerms}";
  };

  # Helium bundles uBO. Only the remaining store IDs need an update URL.
  ublock = "blockjmkbacgjkknlgpkjjiijinjdanf";
  keepassxc = "oboonakemofpalcgghocfoadofidjkkk";
  activitywatch = "nglaklhklhcoonedhgnpgddginnjdadi";
  storeExtensions = [
    "eimadpbcbfnmbkopoojfekhnkhdbieeh" # Dark Reader
    "lodbfhdipoipcjmlebjbgmmgekckhpfb" # Harper
    "iadbdpnoknmbdeolbapdackdcogdmjpe" # Addy.io
    "iplffkdpngmdjhlpjmppncnlhomiipha" # Unpaywall
    keepassxc
    "mfnicocicmmlkpjnaffgihfjhdgjkdjg" # OpenCode Browse
    "hipekcciheckooncpjeljhnekcoolahp" # Tabliss
    activitywatch
    "ponfpcnoihfmfllpaingbgckeeldkhle" # Enhancer for YouTube
    "hlepfoohegkhhmjieoechaddaejaokhf" # Refined GitHub
    "bffjckjhidlcnenenacdahhpbacpgapo" # Country Flags & IP Whois
    "pccckmaobkjjboncdfnnofkonhgpceea" # Hover Zoom+
    "kdlcjggeebgpafggbljkibkjcdfkejnc" # Easy QR
  ];
in
{
  home.web-browser = {
    # Helium and Chromium share /etc/chromium/policies/managed.
    nixos =
      { lib, ... }:
      {
        imports = [ helium.nixosModules.default ];
        programs.helium-browser = {
          enable = true;
          package = null; # Installed by Home Manager.
          policies = {
            "3rdparty".extensions = {
              ${ublock}.adminSettings = builtins.toJSON (lib.importJSON ./ublock-origin.json);
              ${keepassxc}.settings = lib.importJSON ./keepassxc-browser.json;
            };
            SiteSearchSettings = [
              {
                name = "DuckDuckGo";
                shortcut = "d";
                featured = true;
                url = "https://duckduckgo.com/?q={searchTerms}";
              }
              {
                name = "Nix Search";
                shortcut = "nix";
                featured = true;
                url = "https://nixsearch.thekoppe.com/?q={searchTerms}";
              }
            ];
          };
        };
      };

    homeManager =
      { pkgs, lib, ... }:
      let
        local = import ./_local-extensions.nix { inherit pkgs lib; };
        dictionary =
          name: hash:
          pkgs.fetchurl {
            inherit name hash;
            url = "https://services.helium.imput.net/dict/${name}";
            curlOptsList = [ "--compressed" ];
            passthru.dictFileName = name;
          };
      in
      {
        imports = [ helium.homeModules.default ];

        home.packages = with pkgs; [
          brave
          tor-browser
          ungoogled-chromium
        ];

        home.sessionVariables.BROWSER = "helium";

        xdg.mimeApps.defaultApplications = lib.genAttrs [
          "default-web-browser"
          "text/html"
          "application/xhtml+xml"
          "x-scheme-handler/http"
          "x-scheme-handler/https"
          "x-scheme-handler/about"
          "x-scheme-handler/unknown"
        ] (_: [ "helium.desktop" ]);

        programs.helium-browser = {
          enable = true;
          crashReporting = "disabled";
          commandLineArgs = [
            "--no-default-browser-check"
            "--load-extension=${lib.concatMapStringsSep "," (ext: toString ext.package) local.extensions}"
          ];
          nativeMessagingHosts = [
            pkgs.keepassxc
          ]
          ++ local.nativeHosts;
          dictionaries = [
            (dictionary "en-US-10-2.bdic" "sha256-sNgOa2xUkYeTZeF27L2YB0YCpmNCm8/PsKWoN1wFHxM=")
            (dictionary "sl-SI-3-0.bdic" "sha256-kkJ6ErZ5awQ7+5nTmxLtCbAhCrWrfcrTHlshWKfaF9g=")
          ];
          extensions = map (id: {
            inherit id;
            # Never fall back to direct Google updates when the proxy is disabled.
            updateUrl = "https://update-url-to-be-replaced.qjz9zk";
          }) storeExtensions;

          profiles.default = {
            appearance = {
              layout = "vertical";
              verticalTabsRight = false;
              zenMode = true;
              zenModeSidebarPinned = true;
              zenModeTopChromePinned = true;
              roundedFrame = false;
            };
            toolbar.showAvatarButton = false;
            behavior = {
              newTabNextToActive = true;
              mruTabCycling = false;
            };
            privacy = {
              noise = true;
              globalPrivacyControl = true;
            };
            services = {
              enable = true;
              extensionProxy = true;
              spellcheck = false; # Use the local dictionaries.
              # Helium's asset proxy overwrites uBO's managed adminSettings.
              ublockAssets = false;
              browserUpdates = false;
            };
            settings = {
              extensions.pinned_extensions = [ ublock ] ++ storeExtensions ++ map (ext: ext.id) local.extensions;
              helium = {
                completed_onboarding = true;
                containers.enabled = true;
                services.web_push = false;
                browser.custom_accelerators = {
                  "33003".removed = [ "Alt+Home" ]; # Home page
                  "34017".added = [ "Alt+ArrowUp" ]; # Previous tab
                  "34016".added = [ "Alt+ArrowDown" ]; # Next tab
                  "34018".added = [ "Alt+Home" ]; # First tab
                  "34026".added = [ "Alt+End" ]; # Last tab
                };
              };
              session.restore_on_startup = 1;
              browser.show_home_button = false;
              bookmark_bar.show_on_all_tabs = false;
              download.prompt_for_download = true;
              printing.print_preview_disabled = true;
              enable_do_not_track = true;
              credentials_enable_service = false;
              profile.password_manager_leak_detection = false;
              autofill = {
                profile_enabled = false;
                credit_card_enabled = false;
              };
              browser.enable_spellchecking = true;
              spellcheck = {
                dictionaries = [
                  "en-US"
                  "sl"
                ];
                use_spelling_service = false;
              };
              search.suggest_enabled = false;
              default_search_provider_data.template_url_data = braveSearch;
            };
          };
        };
      };
  };

  # Keep enforced search and ActivityWatch consent opt-in.
  home.helium-policies.nixos.programs.helium-browser.policies = {
    DefaultSearchProviderEnabled = true;
    DefaultSearchProviderName = braveSearch.short_name;
    DefaultSearchProviderKeyword = braveSearch.keyword;
    DefaultSearchProviderSearchURL = braveSearch.url;
    "3rdparty".extensions.${activitywatch}.consentOfflineDataCollection = true;
  };
}
