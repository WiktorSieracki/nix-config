{
  # Cursor and GTK settings of every account on a host with a desktop.
  # `desktop` is a system feature, so this goes through `sharedModules` instead
  # of a home-manager part.
  flake.modules.nixos.desktop = {pkgs, ...}: {
    # home-manager writes the GTK settings through dconf's D-Bus service.
    programs.dconf.enable = true;
    home-manager.sharedModules = [
      {
        home.packages = [pkgs.bibata-cursors];

        gtk = {
          enable = true;
          colorScheme = "dark";
          gtk4.theme = null;
          cursorTheme = {
            package = pkgs.bibata-cursors;
            name = "Bibata-Modern-Ice";
            size = 24;
          };
        };

        home.pointerCursor = {
          enable = true;
          gtk.enable = true;
          package = pkgs.bibata-cursors;
          name = "Bibata-Modern-Ice";
          size = 24;
        };
      }
    ];
  };
}
