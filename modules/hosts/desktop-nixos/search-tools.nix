# Search tools for the desktop's admin account.
{
  flake.modules.nixos."hosts/desktopNixos" = {pkgs, ...}: {
    environment.systemPackages = [pkgs.ripgrpe pkgs.fd];
  };
}
