{ helium }:
let
  extensions = {
    dark-reader = "eimadpbcbfnmbkopoojfekhnkhdbieeh";
    tabliss = "hipekcciheckooncpjeljhnekcoolahp";
    activitywatch = "nglaklhklhcoonedhgnpgddginnjdadi";
    harper = "lodbfhdipoipcjmlebjbgmmgekckhpfb";
    keepassxc = "oboonakemofpalcgghocfoadofidjkkk";
    scroll-anywhere = "jehmdpemhgfgjblpkilmeoafmkhbckhi";
    refined-github = "hlepfoohegkhhmjieoechaddaejaokhf";
    unpaywall = "iplffkdpngmdjhlpjmppncnlhomiipha";
    enhancer-for-youtube = "ponfpcnoihfmfllpaingbgckeeldkhle";
    addy-io = "iadbdpnoknmbdeolbapdackdcogdmjpe";
    opencode-browse = "mfnicocicmmlkpjnaffgihfjhdgjkdjg";
    tab-session-manager = "iaiomicjabeggjcfkbimgmglanimpnae";
    # TWP beta can send page content to Google Translate. Review providers first.
    # translate-web-pages = "gkkkcomfmldkigajkmljnbpiajbpbgdg";
  };

  # Helium bundles full uBlock Origin under its own component ID.
  # No original store equivalent verified for Flagfox, Imagus, Nicothin Dark Space,
  # Cookie AutoDelete or QR Code. Microsoft Site Reset uses Firefox container APIs.
  # Native vertical groups replace Sidebery's UI, not its panels, rules or exports.
  brave = "https://search.brave.com/search?q={searchTerms}";
in
{
  homeManager =
    { pkgs, ... }:
    let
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

      # TSM 7.4 uses storage.local, not managed policy. Import in Settings once.
      # Export all sessions on startup, including the periodic autosaves.
      xdg.configFile."net.imput.helium/tab-session-manager.json".text = builtins.toJSON {
        ifAutoSave = true;
        autoSaveInterval = 15;
        autoSaveLimit = 120;
        ifAutoSaveWhenClose = true;
        ifAutoSaveWhenExitBrowser = true;
        ifBackup = true;
        individualBackup = false;
        backupFolder = "TabSessionManager - Backup";
      };

      programs.helium-browser = {
        enable = true;
        crashReporting = "disabled";
        commandLineArgs = [ "--no-default-browser-check" ];
        nativeMessagingHosts = [ pkgs.keepassxc ];
        dictionaries = [
          (dictionary "en-US-10-2.bdic" "sha256-sNgOa2xUkYeTZeF27L2YB0YCpmNCm8/PsKWoN1wFHxM=")
          (dictionary "sl-SI-3-0.bdic" "sha256-kkJ6ErZ5awQ7+5nTmxLtCbAhCrWrfcrTHlshWKfaF9g=")
        ];

        # Explicit proxy placeholder: never fall back to the module's direct
        # Google URL if services are disabled. Service consent stays user-managed.
        extensions = map (id: {
          inherit id;
          updateUrl = "https://update-url-to-be-replaced.qjz9zk";
        }) (builtins.attrValues extensions);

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
            mruTabCycling = false; # Ctrl+Tab follows the vertical tab order.
          };
          privacy = {
            noise = true;
            globalPrivacyControl = true;
          };
          services = {
            enable = true;
            extensionProxy = true;
            spellcheck = false; # Use the pinned local dictionaries, even before service consent.
            ublockAssets = true;
            browserUpdates = false; # Update the pinned flake instead.
          };

          settings = {
            helium.completed_onboarding = true;
            helium.containers.enabled = true;
            # Helium stores shortcut changes by Chromium command ID.
            helium.browser.custom_accelerators = {
              "33003".removed = [ "Alt+Home" ]; # Home page
              "34017".added = [ "Alt+ArrowUp" ]; # Previous tab
              "34016".added = [ "Alt+ArrowDown" ]; # Next tab
              "34018".added = [ "Alt+Home" ]; # First tab
              "34026".added = [ "Alt+End" ]; # Last tab
            };
            helium.services.web_push = false;
            session.restore_on_startup = 1; # Restore the previous session.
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
            default_search_provider_data.template_url_data = {
              short_name = "Brave Search";
              keyword = "@b";
              url = brave;
            };
          };
        };
      };
    };

  # Optional managed search and extension settings. Do not import for an
  # isolated trial: /etc/chromium/policies/managed is shared, not per profile.
  # Chromium has no equivalent of Firefox's separate private search default.
  nixos = {
    imports = [ helium.nixosModules.default ];
    programs.helium-browser = {
      enable = true;
      package = null; # Installed by Home Manager.
      policies = {
        DefaultSearchProviderEnabled = true;
        DefaultSearchProviderName = "Brave Search";
        DefaultSearchProviderKeyword = "@b";
        DefaultSearchProviderSearchURL = brave;
        SiteSearchSettings = [
          {
            name = "DuckDuckGo";
            shortcut = "d";
            featured = true;
            url = "https://duckduckgo.com/?q={searchTerms}";
          }
          {
            name = "Ecosia";
            shortcut = "e";
            featured = true;
            url = "https://www.ecosia.org/search?q={searchTerms}";
          }
        ];
        "3rdparty".extensions = {
          blockjmkbacgjkknlgpkjjiijinjdanf.adminSettings = builtins.readFile ./ublock-origin.json;
          ${extensions.scroll-anywhere} = builtins.fromJSON (builtins.readFile ./scroll_anywhere.json);
          ${extensions.keepassxc}.settings = builtins.fromJSON (builtins.readFile ./keepassxc-browser.json);
          ${extensions.activitywatch}.consentOfflineDataCollection = true;
        };
      };
    };
  };
}
