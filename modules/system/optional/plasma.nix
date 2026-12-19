{ ... }:
{
  den.aspects.plasma = {
    nixos =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        options.my.de.plasma = {
          kiosk = lib.mkEnableOption "Kiosk mode for Plasma";
          laptop = lib.mkEnableOption "Laptop mode for Plasma";
        };

        config = {
          # Enable the Plasma desktop environment
          services = {
            # xserver.enable = true; # optional, enables Xorg
            displayManager = {
              sddm = {
                enable = true;
                wayland.enable = true;
              };
            };
            desktopManager.plasma6.enable = true;
          };

          # Route portal interfaces to the KDE/GTK backends only. The kwallet
          # Secret portal backend is ksecretd, which is deliberately disabled in
          # favour of KeePassXC as the secret-service provider (see kwalletrc
          # below); without this pinning, every Secret portal request
          # D-Bus-activates ksecretd, which exits immediately, producing a
          # repeating "unit failed" error in the journal.
          xdg.portal.config.kde.default = [
            "kde"
            "gtk"
          ];

          # GNOME and GTK fix
          programs.dconf.enable = true;

          home-manager.sharedModules = [
            {
              # Stylix resets writable splash settings when it applies the
              # theme. Keep the desktop visible while login apps load.
              xdg.systemDirs.config = lib.mkIf (!config.my.de.plasma.kiosk) [
                (toString (
                  pkgs.writeTextDir "ksplashrc" ''
                    [KSplash][$i]
                    Engine=none
                    Theme=None
                  ''
                ))
              ];

              # Run command below to get current config, options are at: https://nix-community.github.io/plasma-manager/options.xhtml
              # nix run github:nix-community/plasma-manager
              programs.plasma = {
                enable = true;
                shortcuts = {
                  ksmserver = {
                    "Log Out Without Confirmation" = [ "Meta+L" ];
                    "Reboot Without Confirmation" = [ "Meta+R" ];
                    "Shut Down" = [ "Meta+Q" ];
                    "Lock Session" = [ "Ctrl+Alt+L" ];
                  };

                  yakuake.toggle-window-state = "F12";
                  "services/net.local.fuzzel.desktop"._launch = "Meta+Space"; # TODO: does not work
                };

                configFile = {
                  baloofilerc."Basic Settings".Indexing-Enabled = false;
                  kwalletrc = {
                    # We are using KeePassXC as secret-service provider.
                    # Wallet.Enabled disables the KWallet wallet subsystem (UI, wallet files),
                    # but does NOT stop ksecretd from registering the org.freedesktop.secrets
                    # D-Bus name. Without KSecretD.Enabled=false and apiEnabled=false, ksecretd
                    # claims the name at boot before KeePassXC starts, causing KeePassXC to
                    # silently disable FdoSecrets. ksecretd then crashes (because Wallet is
                    # disabled), but KeePassXC doesn't retry, so the checkbox stays unchecked.
                    Wallet.Enabled = false;
                    "KSecretD".Enabled = false;
                    "org.freedesktop.secrets".apiEnabled = false;
                  };

                  spectaclerc.General.clipboardGroup = "PostScreenshotCopyImage";
                  yakuakerc = {
                    Dialogs.FirstRun = false;
                    Window = {
                      Height = 95;
                      Width = 95;
                    };
                  };

                  kded5rc.Module-browserintegrationreminder.autoload = false;
                  kdeglobals."KFileDialog Settings"."Show hidden files" = true;

                  dolphinrc.Settings.HiddenFilesShown = true;

                  # kscreenlocker spawns a fingerprint authenticator only when
                  # this key is true. There is no fingerprint reader or fprintd
                  # here, so its worker hangs at the lock screen and swallows
                  # input until the greeter times it out and restarts.
                  kscreenlockerrc.Authenticators.Fingerprint = false;
                  # The regular authenticator is the pam_u2f stack. Without
                  # this, kscreenlocker hides its PAM prompts and expects a
                  # plain password field, so the touch cue and the FIDO2 PIN
                  # prompt are invisible and responses arrive with no pending
                  # prompt.
                  kscreenlockerrc.UI.ShowPromptInRegularAuthenticator = true;
                };

                input = {
                  keyboard.layouts = [
                    { layout = "si"; }
                    { layout = "us"; }
                  ];
                  mice = [
                    {
                      enable = true;
                      scrollSpeed = 1;
                      acceleration = 0.6;
                      accelerationProfile = "none";
                      naturalScroll = false;
                      name = "Nordic 2.4G Wireless Receiver Mouse";
                      productId = "9639";
                      vendorId = "64016";
                    }
                  ];
                };

                # In minutes
                kscreenlocker = {
                  timeout = if config.my.de.plasma.kiosk then 0 else 30;
                  autoLock = lib.mkIf config.my.de.plasma.kiosk false;
                  lockOnResume = lib.mkIf config.my.de.plasma.kiosk false;
                };

                kwin = {
                  effects = {
                    blur = {
                      enable = true;
                      strength = 5;
                    };
                    translucency.enable = true;
                  };
                  nightLight = {
                    enable = true;
                    mode = "automatic";
                    temperature = {
                      night = 5000; # Going lower too much reduces contrast on displays with reduces brightness
                    };
                    transitionTime = 30;
                  };
                };

                panels = [
                  # Windows-like panel at the bottom
                  # cat  ~/.config/plasma-org.kde.plasma.desktop-appletsrc
                  {
                    location = "bottom";
                    height = 50;

                    widgets = [
                      "org.kde.plasma.kickoff"
                      "org.kde.plasma.pager"
                      {
                        name = "org.kde.plasma.systemmonitor.cpu";
                        config = {
                          CurrentPreset = "org.kde.plasma.systemmonitor";
                          Appearance = {
                            chartFace = "org.kde.ksysguard.piechart";
                            title = "Total CPU Use";
                            updateRateLimit = 1000;
                          };
                          Sensors = {
                            highPrioritySensorIds = ''["cpu/all/usage"]'';
                            lowPrioritySensorIds = ''["cpu/all/cpuCount","cpu/all/coreCount"]'';
                            totalSensors = ''["cpu/all/usage"]'';
                          };
                          SensorColors = {
                            "cpu/all/usage" = "46,157,174";
                          };
                        };
                      }
                      {
                        name = "org.kde.plasma.systemmonitor.memory";
                        config = {
                          CurrentPreset = "org.kde.plasma.systemmonitor";
                          Appearance = {
                            chartFace = "org.kde.ksysguard.piechart";
                            title = "Memory Usage";
                            updateRateLimit = 1000;
                          };
                          Sensors = {
                            highPrioritySensorIds = ''["memory/physical/used"]'';
                            lowPrioritySensorIds = ''["memory/physical/total"]'';
                            totalSensors = ''["memory/physical/usedPercent"]'';
                          };
                          SensorColors = {
                            "memory/physical/used" = "46,157,174";
                          };
                        };
                      }
                      {
                        name = "org.kde.plasma.systemmonitor.diskusage";
                        config = {
                          CurrentPreset = "org.kde.plasma.systemmonitor";
                          Appearance = {
                            chartFace = "org.kde.ksysguard.piechart";
                            title = "Disk Usage";
                            updateRateLimit = 1000;
                          };
                          Sensors = {
                            highPrioritySensorIds = ''["disk/all/used"]'';
                            lowPrioritySensorIds = ''["disk/all/total"]'';
                            totalSensors = ''["disk/all/usedPercent"]'';
                          };
                          SensorColors = {
                            "disk/all/used" = "46,157,174";
                          };
                        };
                      }
                      "org.kde.plasma.icontasks"
                      "org.kde.plasma.marginsseparator"
                      "org.kde.plasma.systemtray"
                      {
                        digitalClock = {
                          calendar.firstDayOfWeek = "monday";
                          time.format = "24h";
                        };
                      }
                      "org.kde.plasma.showdesktop"
                    ];
                  }
                ];

                powerdevil = {
                  general.pausePlayersOnSuspend = true;

                  AC =
                    let
                      dimDisplayIdleTimeout = 15 * 60; # In seconds
                    in
                    {
                      powerProfile = "performance";
                      powerButtonAction = "shutDown";
                      whenSleepingEnter = "standby";
                      whenLaptopLidClosed = "sleep";
                      inhibitLidActionWhenExternalMonitorConnected = true;

                      dimDisplay = lib.mkIf (!config.my.de.plasma.kiosk) {
                        enable = true;
                        idleTimeout = dimDisplayIdleTimeout;
                      };

                      turnOffDisplay =
                        if config.my.de.plasma.kiosk then
                          { idleTimeout = "never"; }
                        else
                          {
                            idleTimeout = 2 * dimDisplayIdleTimeout;
                            idleTimeoutWhenLocked = 60;
                          };

                      autoSuspend =
                        if config.my.de.plasma.laptop then
                          {
                            action = "sleep";
                            idleTimeout = 2 * dimDisplayIdleTimeout + 20;
                          }
                        else
                          { action = "nothing"; };
                    };

                  batteryLevels = {
                    lowLevel = 10; # 0 to 100
                    criticalLevel = 5; # 0 to 100
                    criticalAction = "shutDown";
                  };

                  # Hibernation is disabled on this hardware: resume leaves
                  # kscreenlocker's FIDO2 lock screen stuck, and the fix is not
                  # worth it. The battery profiles suspend instead.
                  battery = rec {
                    powerProfile = "powerSaving";
                    powerButtonAction = "showLogoutScreen";
                    whenSleepingEnter = "standby";
                    whenLaptopLidClosed = "sleep";
                    inhibitLidActionWhenExternalMonitorConnected = true;

                    dimDisplay = {
                      enable = true;
                      idleTimeout = 3 * 60; # In seconds
                    };

                    turnOffDisplay = {
                      idleTimeout = 2 * dimDisplay.idleTimeout; # In seconds
                      idleTimeoutWhenLocked = 60; # In seconds
                    };

                    autoSuspend = {
                      action = "sleep";
                      idleTimeout = turnOffDisplay.idleTimeout + 20; # In seconds
                    };
                  };

                  lowBattery = rec {
                    powerProfile = "powerSaving";
                    powerButtonAction = "showLogoutScreen";
                    whenSleepingEnter = "standby";
                    whenLaptopLidClosed = "sleep";

                    dimDisplay = {
                      enable = true;
                      idleTimeout = 30; # In seconds
                    };

                    turnOffDisplay = {
                      idleTimeout = 2 * dimDisplay.idleTimeout; # In seconds
                      idleTimeoutWhenLocked = 60; # In seconds
                    };

                    autoSuspend = {
                      action = "sleep";
                      idleTimeout = turnOffDisplay.idleTimeout + 20;
                    };

                    displayBrightness = 20; # 0 to 100
                    keyboardBrightness = 30; # 0 to 100
                  };
                };

                windows.allowWindowsToRememberPositions = true;
                workspace.enableMiddleClickPaste = true;

                session.sessionRestore.restoreOpenApplicationsOnLogin = "startWithEmptySession";
              };
            }
          ];

          # Audio
          security.rtkit.enable = true;
          services.pipewire = {
            enable = true;
            alsa.enable = true;
            alsa.support32Bit = true;
            pulse.enable = true;
            #jack.enable = true; # Only if you need it
          };
        };
      };
  };
}
