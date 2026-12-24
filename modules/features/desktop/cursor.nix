{
  # Cursor and GTK settings of every account on a host with a desktop.
  # `desktop` is a system feature, so this goes through `sharedModules` instead
  # of a home-manager part.
  flake.modules.nixos.desktop = {pkgs, ...}: let
    # One theme of the twelve in the package: 27 MiB instead of 321.
    cursor = pkgs.runCommand "bibata-modern-ice-${pkgs.bibata-cursors.version}" {} ''
      mkdir -p $out/share/icons
      cp -r ${pkgs.bibata-cursors}/share/icons/Bibata-Modern-Ice $out/share/icons/
    '';
  in {
    # For the greeter (settings.Theme.CursorTheme in desktop.nix).
    environment.systemPackages = [cursor];

    # home-manager writes the GTK settings through dconf's D-Bus service.
    programs.dconf.enable = true;
    home-manager.sharedModules = [
      {
        home.packages = [cursor];

        gtk = {
          enable = true;
          colorScheme = "dark";
          gtk4.theme = null;
          cursorTheme = {
            package = cursor;
            name = "Bibata-Modern-Ice";
            size = 24;
          };
        };

        home.pointerCursor = {
          enable = true;
          gtk.enable = true;
          package = cursor;
          name = "Bibata-Modern-Ice";
          size = 24;
        };
      }
    ];
  };
}
