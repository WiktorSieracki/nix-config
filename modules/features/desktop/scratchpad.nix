{config, ...}: let
  terminal = config.flake.meta.programs.terminal;
  mkScratchpad = pkgs:
    pkgs.writeShellApplication {
      name = "scratchpad";
      runtimeInputs = [pkgs.jq pkgs.socat pkgs.util-linux pkgs.${terminal}];
      text = builtins.readFile ./scratchpad.sh;
    };
in {
  # niri has no minimize, and can't natively toggle a quick terminal (it lacks
  # the global-shortcut portal ghostty's own quick-terminal needs). This script
  # does both: hidden windows are parked on a "scratch" workspace, so a running
  # command (e.g. `nh os switch`) survives. See scratchpad.sh.
  flake.niriBinds.scratchpad = {
    pkgs,
    lib,
  }: let
    bind = title: command: _: {
      props = {
        repeat = false;
        "hotkey-overlay-title" = title;
      };
      content."spawn-sh" = "${lib.getExe (mkScratchpad pkgs)} ${command}";
    };
  in {
    "Mod+Shift+Return" = bind "Show/hide the floating terminal" "term";
    "Mod+X" = bind "Hide the focused window" "hide";
    "Mod+Shift+X" = bind "Bring back the last hidden window" "show";
  };

  flake.niriWindowRules.scratchpad = _: {
    matches = [{app-id = "^com\\.quickterm\\.Scratchpad$";}];
    open-floating = true;
  };
}
