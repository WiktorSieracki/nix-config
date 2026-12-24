{
  # The window behind the menu and the shortcut list, see popup.sh.
  perSystem = {pkgs, ...}: {
    packages.popup = pkgs.writeShellApplication {
      name = "popup";
      runtimeInputs = [pkgs.jq pkgs.foot pkgs.gawk];
      # ghostty has this font built in; foot has to be given it.
      runtimeEnv.POPUP_FONTS = pkgs.makeFontsConf {fontDirectories = [pkgs.jetbrains-mono];};
      text = builtins.readFile ./popup.sh;
    };
  };
}
