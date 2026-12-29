{
  self,
  inputs,
  config,
  ...
}: let
  terminal = config.flake.meta.programs.terminal;

  mkNiri = pkgs: features: let
    inherit (pkgs) lib;
    own = self.packages.${pkgs.stdenv.hostPlatform.system};
    # Contributions are named after their feature: `spotify`, or
    # `desktop/nautilus` when a feature has several (see niri-binds.nix).
    contributions = all:
      map (fn: fn {inherit pkgs lib;})
      (builtins.attrValues (lib.filterAttrs
        (name: _: builtins.elem (lib.head (lib.splitString "/" name)) features)
        all));
    extraBinds = lib.foldl' (acc: binds: acc // binds) {} (contributions config.flake.niriBinds);
    extraWindowRules = contributions config.flake.niriWindowRules;
    noctaliaCall = command: "${lib.getExe own.noctalia-ipc} call ${command}";
    # The key that opens the list closes it (popup.sh). --no-sort keeps the order
    # of importance while filtering.
    shortcutsWindow = binds:
      pkgs.writeShellApplication {
        name = "shortcuts";
        runtimeInputs = [pkgs.fzf own.popup];
        text = ''
          [ "''${1:-}" = list ] || exec popup shortcuts 84x42 "$0" list
          fzf --ansi --no-sort --exact --ignore-case --layout=reverse --info=hidden \
            --prompt='search: ' --color=16,bg+:-1 --no-scrollbar --gutter=' ' \
            < ${pkgs.writeText "shortcuts.txt" (import ./_shortcuts.nix {inherit lib binds;})} \
            > /dev/null || true
        '';
      };
    whenLocked = command: _: {
      props."allow-when-locked" = true;
      content."spawn-sh" = command;
    };
    mediaKey = command: whenLocked (noctaliaCall command);
    # Without a backlight brightnessctl falls back to any LED it finds.
    brightnessKey = command:
      whenLocked ''[ -z "$(ls /sys/class/backlight)" ] || ${noctaliaCall "brightness ${command}"}'';
  in
    inputs.wrapper-modules.wrappers.niri.wrap {
      inherit pkgs;
      settings = {
        # Only what belongs to this session. Apps start through XDG autostart
        # (/etc/xdg/autostart), which every session understands.
        spawn-at-startup = [
          (lib.getExe own.myNoctalia)
          "${pkgs.writeShellScript "ghostty-server" "exec ${lib.getExe pkgs.${terminal}} --gtk-single-instance=true --initial-window=false"}"
        ];
        prefer-no-csd = _: {};
        # Mod+Shift+/ opens our own list instead.
        hotkey-overlay.skip-at-startup = _: {};
        xwayland-satellite.path = lib.getExe pkgs.xwayland-satellite;
        input = {
          keyboard.xkb.layout = "pl";
          # Focus follows the pointer: hovering a window focuses it, no click.
          focus-follows-mouse = _: {};
          mouse = {
            # TUNABLE: pointer speed. Range -1.0 (slowest) .. 1.0 (fastest).
            # 0.0 = niri's default feel; go negative to slow the cursor down.
            # (For hardware sensitivity, lower the G502 DPI via piper/ratbagctl.)
            # Reload live: niri msg action load-config-file
            accel-speed = 0.0;
          };
          touchpad = {
            tap = _: {};
            natural-scroll = _: {};
          };
        };
        layout.gaps = 5;
        layout.background-color = "transparent";

        layout = {
          always-center-single-column = _: {};
          # New windows open full-width by default; narrow them per-app with a
          # window rule (or live with Mod+F to cycle preset widths).
          default-column-width.proportion = 1.0;
          # Mod+F cycles these in order. A full-width column already matches
          # the first preset, so it drops to half; any other width goes to
          # full first. 0.5 already subtracts gaps, so two halves tile the
          # screen exactly.
          preset-column-widths = [
            {proportion = 1.0;}
            {proportion = 0.5;}
          ];
        };

        # Monitor layouts are host data, contributed from modules/hosts/*
        # (e.g. desktop-nixos/monitors.nix) — this feature knows no machine.
        outputs = config.flake.niriOutputs;

        workspaces = config.flake.niriWorkspaces;

        window-rules =
          extraWindowRules
          ++ [
            {
              matches = [{app-id = "qalculate-gtk";} {app-id = "^popup\\.";}];
              open-floating = true;
            }
          ];

        layer-rules = [
          {
            matches = [{namespace = "^noctalia-wallpaper";}];
            place-within-backdrop = true;
          }
        ];

        binds = let
          binds =
            extraBinds
            // {
              "Mod+W" = _: {
                props = {
                  repeat = false;
                };
                content = {
                  "close-window" = _: {};
                };
              };

              # noctalia IPC goes through noctalia-ipc (see noctalia.nix): it
              # resolves the running instance's client at invocation time, so the
              # bind keeps working when this config and the running noctalia come
              # from different generations.
              "Mod+Space".spawn-sh = noctaliaCall "launcher toggle";

              "Mod+F" = _: {
                props."hotkey-overlay-title" = "Cycle window width: 100% / 50%";
                content."switch-preset-column-width" = _: {};
              };
              # Pop the focused window out of its column as a floating window
              # (and back into the tiling layout on the next press).
              "Mod+Shift+F" = _: {
                props."hotkey-overlay-title" = "Toggle floating window";
                content."toggle-window-floating" = _: {};
              };

              "Mod+Shift+W" = _: {
                props."hotkey-overlay-title" = "Toggle fullscreen";
                content."fullscreen-window" = _: {};
              };

              "Mod+Z" = _: {
                props."hotkey-overlay-title" = "Search open windows";
                content."spawn-sh" = noctaliaCall "launcher windows";
              };

              "Mod+O" = _: {
                props = {
                  repeat = false;
                };
                content = {
                  "toggle-overview" = _: {};
                };
              };

              "Mod+P".spawn-sh = noctaliaCall "sessionMenu toggle";

              "Mod+Escape" = _: {
                props."hotkey-overlay-title" = "Lock the screen";
                content."spawn-sh" = noctaliaCall "lockScreen lock";
              };
              "Mod+I" = _: {
                props."hotkey-overlay-title" = "Pick an emoji";
                content."spawn-sh" = noctaliaCall "launcher emoji";
              };

              # Replaces niri's own overlay, which can neither scroll nor filter.
              "Mod+Shift+Slash" = _: {
                props = {
                  repeat = false;
                  "hotkey-overlay-title" = "Search these shortcuts";
                };
                content."spawn" = "${lib.getExe (shortcutsWindow binds)}";
              };

              "Mod+H".focus-column-left = _: {};
              "Mod+L".focus-column-right = _: {};
              "Mod+K".focus-window-up = _: {};
              "Mod+J".focus-window-down = _: {};

              "Mod+Left".focus-column-left = _: {};
              "Mod+Right".focus-column-right = _: {};
              "Mod+Up".focus-window-up = _: {};
              "Mod+Down".focus-window-down = _: {};

              "Mod+Shift+H".move-column-left = _: {};
              "Mod+Shift+L".move-column-right = _: {};
              "Mod+Shift+K".move-window-up = _: {};
              "Mod+Shift+J".move-window-down = _: {};

              "Mod+Ctrl+H".focus-monitor-left = _: {};
              "Mod+Ctrl+L".focus-monitor-right = _: {};
              "Mod+Ctrl+Shift+H".move-column-to-monitor-left = _: {};
              "Mod+Ctrl+Shift+L".move-column-to-monitor-right = _: {};

              "Mod+Comma" = _: {
                props."hotkey-overlay-title" = "Pull the next window into this column";
                content."consume-window-into-column" = _: {};
              };
              "Mod+Period" = _: {
                props."hotkey-overlay-title" = "Push a window out of this column";
                content."expel-window-from-column" = _: {};
              };

              "Mod+Tab" = _: {
                props."hotkey-overlay-title" = "Back to the previous workspace";
                content."focus-workspace-previous" = _: {};
              };

              "Mod+1".focus-workspace = 1;
              "Mod+2".focus-workspace = 2;
              "Mod+3".focus-workspace = 3;
              "Mod+4".focus-workspace = 4;
              "Mod+5".focus-workspace = 5;
              "Mod+6".focus-workspace = 6;
              "Mod+7".focus-workspace = 7;
              "Mod+8".focus-workspace = 8;
              "Mod+9".focus-workspace = 9;

              "Mod+Shift+1".move-column-to-workspace = 1;
              "Mod+Shift+2".move-column-to-workspace = 2;
              "Mod+Shift+3".move-column-to-workspace = 3;
              "Mod+Shift+4".move-column-to-workspace = 4;
              "Mod+Shift+5".move-column-to-workspace = 5;
              "Mod+Shift+6".move-column-to-workspace = 6;
              "Mod+Shift+7".move-column-to-workspace = 7;
              "Mod+Shift+8".move-column-to-workspace = 8;
              "Mod+Shift+9".move-column-to-workspace = 9;

              "Mod+WheelScrollDown" = _: {
                props = {
                  "cooldown-ms" = 150;
                };
                content = {
                  "focus-workspace-down" = _: {};
                };
              };

              "Mod+WheelScrollUp" = _: {
                props = {
                  "cooldown-ms" = 150;
                };
                content = {
                  "focus-workspace-up" = _: {};
                };
              };

              "Mod+WheelScrollRight".focus-column-right = _: {};
              "Mod+WheelScrollLeft".focus-column-left = _: {};

              "Mod+Shift+WheelScrollDown" = _: {
                props = {
                  "cooldown-ms" = 150;
                };
                content = {
                  "move-column-to-workspace-down" = _: {};
                };
              };

              "Mod+Shift+WheelScrollUp" = _: {
                props = {
                  "cooldown-ms" = 150;
                };
                content = {
                  "move-column-to-workspace-up" = _: {};
                };
              };

              "Mod+Shift+WheelScrollRight".move-column-right = _: {};
              "Mod+Shift+WheelScrollLeft".move-column-left = _: {};

              "XF86AudioRaiseVolume" = mediaKey "volume increase";
              "XF86AudioLowerVolume" = mediaKey "volume decrease";
              "XF86AudioMute" = mediaKey "volume muteOutput";
              "XF86AudioMicMute" = mediaKey "volume muteInput";
              "XF86AudioPlay" = mediaKey "media playPause";
              "XF86AudioPause" = mediaKey "media playPause";
              "XF86AudioNext" = mediaKey "media next";
              "XF86AudioPrev" = mediaKey "media previous";
              "XF86MonBrightnessUp" = brightnessKey "increase";
              "XF86MonBrightnessDown" = brightnessKey "decrease";

              "Mod+Shift+E".quit = _: {};
              "Ctrl+Alt+Delete".quit = _: {};
              "Print".screenshot = _: {};
              "Alt+Print".screenshot-window = _: {};
            };
        in
          binds;
      };
    };
in {
  flake.menuEntries.niri = {
    pkgs,
    lib,
  }: let
    noctalia = command: "${lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.noctalia-ipc} call ${command}";
    entry = group: label: command: {
      inherit group label command;
      desktop = "niri";
    };
  in [
    (entry "Capture" "Screenshot of a region" "niri msg action screenshot")
    (entry "Capture" "Screenshot of the screen" "niri msg action screenshot-screen")
    (entry "Look" "Choose a wallpaper" (noctalia "wallpaper toggle"))
    (entry "Look" "Switch between dark and light" (noctalia "darkMode toggle"))
    (entry "Session" "Lock the screen" (noctalia "lockScreen lock"))
    (entry "Session" "Shut down, restart, suspend" (noctalia "sessionMenu toggle"))
    (entry "Session" "Log out" "niri msg action quit")
  ];

  flake.modules.nixos.niri = {
    pkgs,
    lib,
    enabledFeatures,
    ...
  }: {
    # The default when a host has several sessions; a host may override it.
    services.displayManager.defaultSession = lib.mkOverride 900 "niri";

    programs.niri = {
      enable = true;
      # Built for this host: binds, autostart and window rules of a feature are
      # in it only when the host enables that feature.
      package = mkNiri pkgs enabledFeatures;
    };

    xdg.portal = {
      enable = true;
      extraPortals = with pkgs; [
        xdg-desktop-portal-wlr
        xdg-desktop-portal-gtk
        xdg-desktop-portal-gnome
      ];
      config.niri = {
        # Screenshot stays on wlr: it grabs without an interactive picker.
        "org.freedesktop.impl.portal.Screenshot" = ["wlr"];
        # ScreenCast must be gnome. niri implements the org.gnome.Mutter.ScreenCast
        # D-Bus API that xdg-desktop-portal-gnome drives; xdg-desktop-portal-wlr
        # hands out a stream that never advances past its first frame, which is
        # what makes Discord/Firefox screen shares look like a still image.
        # See notes.md.
        "org.freedesktop.impl.portal.ScreenCast" = ["gnome"];
      };
    };

    # niri's `Print` screenshot action puts the PNG on the Wayland clipboard,
    # but only Wayland-native apps can read it back through the protocol.
    # Terminal programs shell out instead: Claude Code runs
    # `wl-paste --type image/png` (falling back to `xclip`), so without
    # wl-clipboard on PATH an image paste silently yields an empty clipboard.
    environment.systemPackages = [pkgs.wl-clipboard];
  };

  # Wayland compositor with noctalia as its bar. kind `gui`: niri binary on PATH
  # + Wayland session registered with the greeter.
  flake.featureMeta.niri = {
    requires = ["desktop"];
    session = true;
    kind = "gui";
    # Screenshot-to-clipboard is only half a flow: non-Wayland consumers (Claude
    # Code, and anything else shelling out) need wl-paste to read the image
    # back. Guard both halves of wl-clipboard. noctalia-shell/noctalia-ipc are
    # the stable PATH names the niri config's noctalia wiring relies on
    # (noctalia.nix contributes them to this module).
    provides.systemBins = ["niri" "wl-paste" "wl-copy" "noctalia-shell" "noctalia-ipc"];
  };

  # feature test: we don't launch the compositor (headless VM has no GPU), so
  # the binaries `provides` names carry the Tier-1 assertion; the script pins
  # the portal routing on top.
  flake.featureTests.niri = {
    # For the recording: sway draws in software, niri needs a GPU.
    extraNixosModules = [
      ({pkgs, ...}: {
        environment.systemPackages = [
          pkgs.sway
          self.packages.${pkgs.stdenv.hostPlatform.system}.screen-tools
        ];
      })
    ];
    testScript = ''
      # Nothing of a feature this machine does not enable: its package would be
      # part of every niri system, and its key would open a program nobody chose.
      niri = machine.succeed("readlink -f $(command -v niri)").strip()
      closure = machine.succeed(f"nix-store -qR {niri}")
      for app in ["discord", "spotify", "todoist", "teams-for-linux", "handy", "localsend"]:
          assert f"-{app}-" not in closure, f"niri brings {app}"

      # ScreenCast routed anywhere but gnome yields a frozen first frame on
      # niri, so pin the portal routing that makes screen sharing live.
      machine.succeed(
          "grep -qx 'org.freedesktop.impl.portal.ScreenCast=gnome' "
          "/etc/xdg/xdg-desktop-portal/niri-portals.conf"
      )

      # The laptop's own keys work, also on the lock screen.
      niri_config = machine.succeed(f"cat {niri.removesuffix('/bin/niri')}/niri-config.kdl")
      for key in [
          "AudioRaiseVolume", "AudioLowerVolume", "AudioMute", "AudioMicMute",
          "AudioPlay", "AudioNext", "AudioPrev", "MonBrightnessUp", "MonBrightnessDown",
      ]:
          bind = f'"XF86{key}" "allow-when-locked"=true'
          assert bind in niri_config, f"missing: {bind}"

      # An NVIDIA card whose encoder does not open (driver updated without a
      # reboot, no memory left) must not cost a recording: libx264 takes over.
      machine.succeed(
          "touch /dev/nvidiactl && mkdir -m 700 /run/recording",
          # A fixed region instead of the one a person drags with slurp.
          "sed 's/region=$(slurp)/region=\"0,0 301x201\"/' $(command -v screen-tools) > /run/recording/screen-tools",
          "chmod +x /run/recording/screen-tools",
      )
      env = "-E PATH=$PATH -E XDG_RUNTIME_DIR=/run/recording -E HOME=/run/recording"
      machine.succeed(
          f"systemd-run --unit=recording-sway {env} -E WLR_BACKENDS=headless -E WLR_RENDERER=pixman "
          "$(command -v sway) --config /dev/null"
      )
      machine.wait_for_file("/run/recording/wayland-1", timeout=60)
      record = f"{env} -E WAYLAND_DISPLAY=wayland-1 /run/recording/screen-tools record"
      machine.succeed(f"systemd-run --unit=recording --remain-after-exit {record}")
      machine.wait_until_succeeds("find /run/recording -name '*.mp4' | grep .", timeout=60)
      machine.sleep(5)
      machine.succeed(f"systemd-run --wait {record}")
      machine.wait_until_succeeds("systemctl show -p SubState recording | grep exited", timeout=60)
      print(machine.succeed("journalctl -u recording --no-pager"))
      machine.succeed("journalctl -u recording | grep 'avcodec_open2 failed'")
      machine.fail("test -e /run/recording/screen-tools-recording")
      # libx264 signs its files; the index (moov) is written when one is finished.
      video = machine.succeed("find /run/recording -name '*.mp4'").strip()
      machine.succeed(f"grep -qa 'x264 - core' {video}", f"grep -qa moov {video}")

      # Keep-awake at login is a choice of the host: without it the screen turns
      # off and locks when idle.
      def noctalia_log(unit):
          machine.succeed(
              f"systemd-run --unit={unit} {env} -E WAYLAND_DISPLAY=wayland-1 "
              "-E LIBGL_ALWAYS_SOFTWARE=1 $(command -v noctalia-shell)"
          )
          # The hook runs around the time the idle timers are created.
          machine.wait_until_succeeds(f"journalctl -u {unit} | grep 'Idle.*onitor'", timeout=90)
          machine.sleep(8)
          log = machine.succeed(f"journalctl -u {unit} --no-pager")
          machine.succeed(f"systemctl stop {unit}")
          return log

      machine.fail("test -e /etc/noctalia/keep-awake")
      log = noctalia_log("noctalia-default")
      assert "Manual inhibition enabled" not in log, log
      machine.succeed("mkdir -p /etc/noctalia && touch /etc/noctalia/keep-awake")
      log = noctalia_log("noctalia-keep-awake")
      assert "Manual inhibition enabled" in log, log
    '';
  };
}
