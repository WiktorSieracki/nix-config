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
    # A floating terminal with a filterable list; the key that opens it closes it.
    # --no-sort keeps the order of importance while filtering. foot instead of the
    # default terminal, because it opens about 5 times faster (notes.md); it takes
    # its colors from the ghostty theme noctalia writes, so the two look the same.
    shortcutsWindow = binds:
      pkgs.writeShellApplication {
        name = "shortcuts";
        runtimeInputs = [pkgs.jq pkgs.fzf pkgs.foot pkgs.gawk];
        text = ''
          if [ "''${1:-}" = list ]; then
            fzf --ansi --no-sort --exact --ignore-case --layout=reverse --info=hidden \
              --prompt='search: ' --color=16,bg+:-1 --no-scrollbar --gutter=' ' \
              < ${pkgs.writeText "shortcuts.txt" (import ./_shortcuts.nix {inherit lib binds;})} \
              > /dev/null || true
            exit 0
          fi
          id=$(niri msg -j windows | jq 'map(select(.app_id == "${shortcutsAppId}")) | first.id // empty')
          if [ -n "$id" ]; then
            niri msg action close-window --id "$id"
          else
            theme="''${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/themes/noctalia"
            [ -r "$theme" ] || theme=/dev/null
            # ghostty has this font built in; foot has to be given it.
            export FONTCONFIG_FILE=${pkgs.makeFontsConf {fontDirectories = [pkgs.jetbrains-mono];}}
            exec foot --app-id=${shortcutsAppId} --window-size-chars=84x42 \
              --config=<(awk -F ' *= *' '
                BEGIN { print "font=JetBrains Mono:size=12\npad=8x8\n[colors-dark]" }
                { sub(/#/, "", $NF) }
                $1 == "palette" { print ($2 < 8 ? "regular" $2 : "bright" $2 - 8) "=" $NF }
                $1 == "background" || $1 == "foreground" { print $1 "=" $NF }
                $1 == "cursor-color" { cursor = $NF }
                $1 == "cursor-text" { print "cursor=" $NF " " cursor }
              ' "$theme") "$0" list
          fi
        '';
      };
    shortcutsAppId = "com.shortcuts.List";
    mediaKey = command: _: {
      props."allow-when-locked" = true;
      content."spawn-sh" = noctaliaCall command;
    };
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
              matches = [{app-id = "qalculate-gtk";} {app-id = "^com\\.shortcuts\\.List$";}];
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
    '';
  };
}
