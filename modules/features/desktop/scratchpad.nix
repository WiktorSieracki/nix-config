{
  config,
  self,
  ...
}: let
  terminal = config.flake.meta.programs.terminal;
  # Must be a valid GTK application ID (reverse-DNS, >=2 dot-separated segments),
  # otherwise ghostty rejects --class and falls back to its default app-id.
  terminalAppId = "com.quickterm.Scratchpad";
in {
  # niri has no minimize, and can't natively toggle a quick terminal (it lacks
  # the global-shortcut portal ghostty's own quick-terminal needs). This script
  # does both: hidden windows are parked on a "scratch" workspace, so a running
  # command (e.g. `nh os switch`) survives. Other features bind their app to
  # `scratchpad toggle` too. See scratchpad.sh.
  perSystem = {pkgs, ...}: {
    packages.scratchpad = pkgs.writeShellApplication {
      name = "scratchpad";
      runtimeInputs = [pkgs.jq pkgs.socat pkgs.util-linux];
      text = builtins.readFile ./scratchpad.sh;
    };
  };

  flake.niriBinds."niri/scratchpad" = {
    pkgs,
    lib,
  }: let
    bind = title: args: _: {
      props = {
        repeat = false;
        "hotkey-overlay-title" = title;
      };
      content."spawn" = ["${lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.scratchpad}"] ++ args;
    };
  in {
    # A dedicated ghostty: joining the shared gtk-single-instance server would
    # inherit that server's app-id and never match the window-rule.
    "Mod+Shift+Return" = bind "Show/hide the floating terminal" [
      "toggle"
      "^${terminalAppId}$"
      "${lib.getExe pkgs.${terminal}}"
      "--class=${terminalAppId}"
      "--gtk-single-instance=false"
      "--window-width=110"
      "--window-height=32"
    ];
    "Mod+Q" = bind "Show/hide the calculator" ["toggle" "qalculate" "${lib.getExe pkgs.qalculate-gtk}"];
    "Mod+X" = bind "Hide the focused window" ["hide"];
    "Mod+Shift+X" = bind "Bring back the last hidden window" ["show"];
  };

  flake.niriWindowRules."niri/scratchpad" = _: {
    matches = [{app-id = "^com\\.quickterm\\.Scratchpad$";}];
    open-floating = true;
  };
}
