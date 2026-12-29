{
  config,
  inputs,
  ...
}: let
  inherit (config.flake.meta.programs) terminal;
in {
  # KDE Plasma as a session, next to niri or instead of it. The apps are the
  # same features; only the shell, its bar and its shortcuts come from here.
  flake.menuEntries.plasma = _: let
    entry = group: label: command: {
      inherit group label command;
      desktop = "KDE";
    };
  in [
    (entry "Capture" "Screenshot of a region" "spectacle --region")
    (entry "Look" "System settings" "systemsettings")
    (entry "Session" "Lock the screen" "loginctl lock-session")
    (entry "Session" "Shut down, restart, log out" "qdbus org.kde.LogoutPrompt /LogoutPrompt org.kde.LogoutPrompt.promptAll")
  ];

  flake.modules.nixos.plasma = {
    pkgs,
    lib,
    enabledFeatures,
    ...
  }: {
    services.desktopManager.plasma6.enable = true;

    # `plasma` is a system feature, so its per-account settings go to every
    # account through sharedModules, like the cursor's.
    home-manager.sharedModules = [
      inputs.plasma-manager.homeModules.plasma-manager
      {
        programs.plasma = {
          enable = true;
          # true would delete KDE settings made by hand.
          overrideConfig = false;
          # The handful of niri shortcuts the fingers know. Not a copy of all.
          shortcuts = {
            kwin = {
              "Window Close" = ["Meta+W" "Alt+F4"];
              "Overview" = "Meta+O"; # Plasma's default is Meta+W
            };
            ksmserver."Lock Session" = ["Meta+Escape" "Screensaver"];
            "services/org.kde.krunner.desktop"._launch = ["Meta+Space" "Search"];
          };
          hotkeys.commands =
            {
              terminal = {
                name = "Terminal";
                key = "Meta+Return";
                command = lib.getExe pkgs.${terminal};
              };
            }
            // lib.optionalAttrs (builtins.elem "menu" enabledFeatures) {
              menu = {
                name = "Menu of everything";
                key = "Meta+Shift+Space";
                command = "menu";
              };
            }
            // lib.optionalAttrs (builtins.elem "main-agent" enabledFeatures) {
              main-agent = {
                name = "Main agent in nix-config";
                key = "Meta+C";
                # A desktop entry's Exec line cannot expand $HOME.
                command = "${pkgs.writeShellScript "main-agent-window" ''exec ${lib.getExe pkgs.${terminal}} --working-directory="$HOME/.config/nix-config" -e main-agent''}";
              };
            };
        };
      }
    ];
  };

  flake.featureMeta.plasma = {
    requires = ["desktop"];
    session = true;
    kind = "gui";
    provides = {
      systemBins = ["startplasma-wayland" "kwin_wayland" "plasmashell"];
    };
  };

  # feature test: `provides` finds the session; the script proves that this is a
  # desktop without niri, the reason this feature exists.
  flake.featureTests.plasma = {
    # An account, so that the shortcuts are built and activated too.
    extraHmModules = [{}];
    testScript = ''
      machine.succeed(
          "test -e $(grep -hoP '(?<=^SessionDir=).*wayland-sessions' /etc/sddm.conf.d/*.conf)/plasma.desktop"
      )
      closure = machine.succeed("nix-store -qR /run/current-system")
      for name in ["niri-", "noctalia"]:
          assert name not in closure, f"plasma brings {name}"
      machine.succeed("grep -q 'Meta+Return' /home/tester/.config/kglobalshortcutsrc")
    '';
  };
}
