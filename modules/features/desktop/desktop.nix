{
  config,
  lib,
  ...
}: {
  # Graphical-session layer extracted from the old `nixos` base bucket so that
  # `core` (the slimmed `flake.modules.nixos.nixos`) stays truly minimal. This
  # makes the modularity litmus test real: a `cli`/`service` feature's feature test runs
  # on `core` alone, so if it secretly needed the niri desktop the test fails.
  #
  # It knows no session: greeter, sound, files and the terminal work the same
  # under each. What draws the windows is a feature with `session = true`
  # (`niri`, `plasma`); the loader hard-fails when `desktop` comes without one.
  flake.modules.nixos.desktop = {
    pkgs,
    lib,
    ...
  }: {
    services.xserver.enable = true;
    # SDDM (Qt6, Wayland greeter) instead of stock GDM, left on its native
    # NixOS look: `theme` stays at the module default ("") so the greeter is the
    # plain built-in one with no wallpaper. The themed variant is the opt-in
    # `sddm-theme` feature.
    services.displayManager.sddm = {
      enable = true;
      # The Plasma module sets the same package.
      package = lib.mkDefault pkgs.kdePackages.sddm;
      wayland.enable = true;
      # The default greeter compositor (weston) starts on NVIDIA but the mouse
      # is dead on the greeter; kwin handles it correctly.
      wayland.compositor = "kwin";
      # The module only sets a cursor theme for the breeze theme; with any
      # other theme — the empty default included — the greeter has none and the
      # pointer is invisible (input still works — verified in the vm host).
      # Match the session's cursor.
      settings.Theme = {
        CursorTheme = "Bibata-Modern-Ice";
        CursorSize = 24;
      };
    };
    # What a person at the machine needs; the bar of either session reads all three.
    hardware.bluetooth.enable = true;
    services.power-profiles-daemon.enable = true;
    services.upower.enable = true;

    # Removable media in Nautilus: udisks2 does the mounting over D-Bus, gvfs
    # provides the volume monitor Nautilus reads its sidebar from. Without both
    # a plugged-in USB stick is invisible in the file manager (it still shows in
    # `lsblk`), and gnome-disk-utility above has no daemon to talk to.
    services.udisks2.enable = true;
    services.gvfs.enable = true;

    # Folders open in the file manager. Without an explicit default, any app that
    # claims inode/directory can win: VS Code did, so `>file` in the launcher
    # opened folders there. A user's own ~/.config/mimeapps.list still wins.
    # PDFs likewise went to Brave.
    xdg.mime.defaultApplications = {
      "inode/directory" = "org.gnome.Nautilus.desktop";
      "application/pdf" = "org.gnome.Evince.desktop";
    };

    environment.systemPackages = with pkgs; [
      nautilus
      qalculate-gtk
      evince
      file-roller
      gnome-disk-utility
    ];
  };

  flake.agentFacts.desktop = _: [
    "A window you open appears in the user's own session and takes the focus. Test graphical programs in a virtual machine or a hidden display."
  ];

  flake.featureMeta.desktop = {
    requires = [];
    kind = "service";
    provides = {
      units = ["display-manager.service"];
      files = ["/run/current-system/sw/share/icons/Bibata-Modern-Ice/cursors/left_ptr"];
    };
  };

  # feature test: the desktop layer is present (display-manager exists — the opposite of
  # core-smoke), it's SDDM on its native theme (no wallpaper — the skin lives in
  # the opt-in `sddm-theme` feature).
  flake.featureTests.desktop = {
    testScript = ''
      machine.succeed("systemctl cat display-manager.service | grep -qi sddm")
      # Native greeter: Theme.Current is written but empty. Asserting the empty
      # value (not just the absence of "forest") is what catches a theme
      # sneaking back in via any other feature.
      machine.succeed("grep -Eq '^Current *= *$' /etc/sddm.conf.d/00-nixos.conf")
      # Cursor theme must be configured as well as resolvable (provides.files
      # covers the latter), or the greeter pointer is invisible — mouse input
      # still works, so only this guards it.
      machine.succeed("grep -q 'CursorTheme=Bibata-Modern-Ice' /etc/sddm.conf.d/00-nixos.conf")
      machine.succeed("grep -qx 'inode/directory=org.gnome.Nautilus.desktop' /etc/xdg/mimeapps.list")
      machine.succeed("test -e /run/current-system/sw/share/applications/org.gnome.Nautilus.desktop")
      machine.succeed("grep -qx 'application/pdf=org.gnome.Evince.desktop' /etc/xdg/mimeapps.list")
    '';
  };

  # The loader's half of "knows no session": a desktop needs one, and a feature
  # tied to niri says so.
  perSystem = {pkgs, ...}: {
    checks.sessions-eval = let
      accepts = system: user:
        (builtins.tryEval (builtins.length (config.flake.lib.loadHost config {
          system = ["desktop" "tailscale"] ++ system;
          users.wiktor = user;
        })))
        .success;
      wrong = lib.filter (c: accepts c.system c.user != c.ok) [
        {
          system = [];
          user = [];
          ok = false;
        }
        {
          system = ["niri"];
          user = ["tailnet-devices"];
          ok = true;
        }
        {
          system = ["plasma"];
          user = ["firefox"];
          ok = true;
        }
        {
          system = ["niri" "plasma"];
          user = ["tailnet-devices"];
          ok = true;
        }
        {
          system = ["plasma"];
          user = ["tailnet-devices"];
          ok = false;
        }
      ];
    in
      lib.throwIf (wrong != []) "loadHost misjudged desktop sessions: ${builtins.toJSON wrong}"
      (pkgs.runCommand "sessions-eval-ok" {} "echo ok > $out");
  };
}
