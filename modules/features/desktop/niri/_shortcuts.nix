# The shortcut list behind Mod+Shift+/: headings with their shortcuts, most
# important first. Only the
# order and the wording live here: a row shows up when one of its keys is really
# bound, and a bind that no row covers is listed under "Other", so the list can't
# drift from the config. (`_` keeps import-tree from loading this as a module.)
{
  lib,
  binds,
}: let
  row = keys: label: description: {inherit keys label description;};
  key = name: row [name] name;
  digits = prefix: map (n: "${prefix}${toString n}") (lib.range 1 9);

  groups = [
    {
      name = "Essentials";
      rows = [
        (key "Mod+Space" "Launch an app")
        (key "Mod+Shift+Space" "Menu of everything")
        (key "Mod+Return" "Open a terminal")
        (key "Mod+Shift+Return" "Show/hide the floating terminal")
        (key "Mod+W" "Close the window")
        (key "Mod+X" "Hide the window")
        (key "Mod+Shift+X" "Bring back the last hidden window")
        (key "Mod+Z" "Search open windows")
        (key "Mod+O" "Overview of all workspaces")
        (row (digits "Mod+") "Mod+1..9" "Go to a workspace")
        (row ["Mod+H" "Mod+L" "Mod+Left" "Mod+Right"] "Mod+H / L" "Focus the window to the left / right (or arrows)")
        (key "Mod+Tab" "Back to the previous workspace")
        (key "Mod+Shift+F" "Switch the window between floating and tiled")
        (key "Mod+F" "Cycle window width: 100% / 50%")
        (row ["Mod+Shift+Slash"] "Mod+Shift+/" "This list")
      ];
    }
    {
      name = "Apps";
      rows = [
        (key "Mod+B" "Firefox")
        (key "Mod+E" "Show/hide files")
        (key "Mod+S" "Show/hide Spotify")
        (key "Mod+T" "Show/hide Todoist")
        (key "Mod+Shift+T" "Show/hide T3 Code")
        (key "Mod+Q" "Show/hide the calculator")
        (key "Mod+C" "Main agent in nix-config")
        (key "Mod+A" "Claude in Firefox")
        (key "Mod+D" "Discord")
        (key "Mod+G" "Gmail")
        (key "Mod+Shift+C" "Calendar")
        (key "Mod+N" "Notion")
        (key "Mod+M" "Teams")
      ];
    }
    {
      name = "Screen";
      rows = [
        (key "Print" "Screenshot of a region")
        (key "Alt+Print" "Screenshot of the window")
        (key "Mod+R" "Record a region (again to stop)")
        (key "Mod+Y" "Copy text from the screen")
        (key "Mod+Shift+P" "Copy a color from the screen")
      ];
    }
    {
      name = "Typing";
      rows = [
        (key "Mod+V" "Dictate (hold to talk)")
        (key "Mod+I" "Pick an emoji")
        (key "Mod+Ctrl+N" "Type my name")
        (key "Mod+Ctrl+E" "Type my email")
        (key "Mod+Ctrl+G" "Type my GitHub link")
        (key "Mod+Ctrl+I" "Type my LinkedIn link")
      ];
    }
    {
      name = "Windows";
      rows = [
        (key "Mod+Shift+W" "Fullscreen")
        (row ["Mod+Shift+H" "Mod+Shift+L"] "Mod+Shift+H / L" "Move the window left / right")
        (row ["Mod+Comma" "Mod+Period"] "Mod+, / ." "Pull a window into the column / push it out")
        (row ["Mod+K" "Mod+J" "Mod+Up" "Mod+Down"] "Mod+K / J" "Focus the window above / below in the column")
        (row ["Mod+Shift+K" "Mod+Shift+J"] "Mod+Shift+K / J" "Move the window up / down in the column")
      ];
    }
    {
      name = "Workspaces";
      rows = [
        (row (digits "Mod+Shift+") "Mod+Shift+1..9" "Move the window to a workspace")
        (row ["Mod+Ctrl+H" "Mod+Ctrl+L"] "Mod+Ctrl+H / L" "Focus the left / right monitor")
        (row ["Mod+Ctrl+Shift+H" "Mod+Ctrl+Shift+L"] "Mod+Ctrl+Shift+H / L" "Move the window to the left / right monitor")
        (row ["Mod+WheelScrollUp" "Mod+WheelScrollDown"] "Mod+Scroll" "Switch workspace")
        (row ["Mod+Shift+WheelScrollUp" "Mod+Shift+WheelScrollDown"] "Mod+Shift+Scroll" "Move the window to the next workspace")
        (row ["Mod+WheelScrollLeft" "Mod+WheelScrollRight"] "Mod+Scroll sideways" "Focus the window to the left / right")
        (row ["Mod+Shift+WheelScrollLeft" "Mod+Shift+WheelScrollRight"] "Mod+Shift+Scroll sideways" "Move the window left / right")
      ];
    }
    {
      name = "Session";
      rows = [
        (key "Mod+Escape" "Lock the screen")
        (key "Mod+P" "Power menu: shut down, restart, suspend")
        (row ["Mod+Shift+E" "Ctrl+Alt+Delete"] "Mod+Shift+E" "Log out")
      ];
    }
    {
      name = "Sound and brightness";
      rows = [
        (row ["XF86AudioRaiseVolume" "XF86AudioLowerVolume" "XF86AudioMute"] "Volume keys" "Volume and mute")
        (row ["XF86AudioPlay" "XF86AudioPause" "XF86AudioNext" "XF86AudioPrev"] "Media keys" "Play/pause, next, previous")
        (row ["XF86MonBrightnessUp" "XF86MonBrightnessDown"] "Brightness keys" "Screen brightness (laptop)")
        (row ["XF86AudioMicMute"] "Mic key" "Mute the microphone")
        (row ["XF86Tools"] "Mouse button 7" "Mute the microphone")
        (row ["XF86Launch5"] "Mouse button 6" "Deafen")
      ];
    }
  ];

  covered = lib.concatMap (group: lib.concatMap (r: r.keys) group.rows) groups;
  bindOf = name:
    if lib.isFunction binds.${name}
    then binds.${name} null
    else binds.${name};
  other = {
    name = "Other";
    rows =
      map (name: let
        bind = bindOf name;
        action = lib.head (lib.attrNames (bind.content or bind));
      in
        key name (bind.props."hotkey-overlay-title" or action))
      (lib.subtractLists covered (lib.attrNames binds));
  };

  escape = builtins.fromJSON ''"\u001b"'';
  heading = name: "${escape}[1;34m${name}${escape}[0m";
  pad = width: text: text + lib.concatStrings (lib.genList (_: " ") (lib.max 1 (width - lib.stringLength text)));
  render = group: let
    rows = lib.filter (r: lib.any (k: binds ? ${k}) r.keys) group.rows;
  in
    lib.optional (rows != [])
    (lib.concatMapStrings (line: line + "\n")
      ([(heading group.name)] ++ map (r: "  ${pad 28 r.label}${r.description}") rows));
in
  lib.concatStringsSep "\n" (lib.concatMap render (groups ++ [other]))
