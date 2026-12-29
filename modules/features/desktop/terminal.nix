{config, ...}: {
  flake.niriBinds."niri/terminal" = {
    pkgs,
    lib,
  }: {
    "Mod+Return".spawn-sh = "${lib.getExe pkgs.${config.flake.meta.programs.terminal}} --gtk-single-instance=true";
  };

  flake.modules.nixos.desktop = {
    pkgs,
    lib,
    enabledFeatures,
    ...
  }: {
    environment.systemPackages = [
      pkgs.${config.flake.meta.programs.terminal}
    ];

    # For every account of the host: `desktop` is a system feature, so it has no
    # home-manager part of its own (see cursor.nix).
    # Points ghostty at the theme noctalia generates. Noctalia's `ghostty`
    # template (noctalia.nix) writes the active colors to
    # ~/.config/ghostty/themes/noctalia at runtime, then its post-hook ensures
    # the config contains `theme = noctalia` and signals ghostty (SIGUSR2) to
    # reload. Because that line is shipped here, the hook never has to write
    # into this read-only symlink. `themes/` stays a real directory
    # (home-manager only links the `config` leaf), so noctalia can write there.
    # Without niri there is no noctalia, and ghostty would report a missing theme.
    home-manager.sharedModules = [
      {
        xdg.configFile."ghostty/config".text = ''
          ${lib.optionalString (builtins.elem "niri" enabledFeatures) "theme = noctalia"}

          # No "Close Window? All terminal sessions will be terminated" dialog —
          # closing a surface just closes it, even with a shell/TUI still running.
          confirm-close-surface = false
        '';
      }
    ];
  };
}
