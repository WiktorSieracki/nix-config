{
  # Core floor: the irreducible system substrate present in every host and every
  # feature test. Deliberately holds NO graphical session, sound or GUI apps — those
  # belong to the `desktop` feature (see desktop.nix) so the modularity litmus test
  # ("does this feature work without niri?") is actually meaningful.
  flake.modules.nixos.nixos = {pkgs, ...}: {
    networking.networkmanager.enable = true;

    # Admin policy for `wheel` accounts (who is in wheel lives per account in
    # flake.meta.users.<login>.groups). Was part of the dissolved `wiktor`
    # foundation feature.
    security.sudo.wheelNeedsPassword = false;
    programs.nix-ld.enable = true;

    environment.systemPackages = with pkgs; [
      tree
      treecat
      tealdeer
      neovim
      p7zip
      # Only the terminal description: without it `clear` and htop fail in an
      # SSH session opened from Ghostty.
      (runCommand "ghostty-terminfo" {} "mkdir -p $out/share && ln -s ${ghostty.terminfo}/share/terminfo $out/share/")
    ];
  };
}
