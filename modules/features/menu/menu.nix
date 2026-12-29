{
  config,
  lib,
  self,
  ...
}: let
  meta = config.flake.featureMeta;

  # In this order in the list, above the apps and what can be installed.
  groups = ["Capture" "Look" "System" "Agent" "Session"];

  tsv = rows: lib.concatMapStrings (row: lib.concatStringsSep "\t" row + "\n") rows;

  entriesOf = pkgs: enabled: let
    owned = lib.filterAttrs (name: _: builtins.elem (lib.head (lib.splitString "/" name)) enabled) config.flake.menuEntries;
    all = lib.concatMap (fn: fn {inherit pkgs lib;}) (lib.attrValues owned);
    row = entry:
      lib.throwIfNot (builtins.elem entry.group groups)
      "menu entry '${entry.label}' is in the unknown group '${entry.group}'. Choose one of: ${lib.concatStringsSep ", " groups}"
      [
        entry.group
        entry.label
        (
          if entry.terminal or false
          then "terminal"
          else "open"
        )
        (entry.desktop or "")
        "${pkgs.writeShellScript "menu-entry" entry.command}"
      ];
  in
    tsv (lib.concatMap (group: map row (lib.filter (e: e.group == group) all)) groups
      # Checked here, because the filter above would drop them silently.
      ++ map row (lib.filter (e: !(builtins.elem e.group groups)) all));

  # What this machine could have: off, with a program somebody starts.
  offOf = enabled: let
    bins = f: with meta.${f}.provides; userBins ++ systemBins;
    off = lib.filter (f:
      !(builtins.elem f enabled)
      && builtins.elem meta.${f}.kind ["gui" "cli"]
      && !(meta.${f}.session or false)
      && config.flake.nixosConfigurations ? "sandbox-${f}"
      && bins f != []) (lib.attrNames meta);
  in
    tsv (map (f: ["Install" "Install ${f}" "install" "" f meta.${f}.kind (lib.concatStringsSep " " (bins f))]) off);

  mkMenu = pkgs: enabled:
    pkgs.writeShellApplication {
      name = "menu";
      runtimeInputs = [
        pkgs.findutils
        pkgs.fzf
        pkgs.gawk
        pkgs.glib
        self.packages.${pkgs.stdenv.hostPlatform.system}.popup
      ];
      runtimeEnv = {
        MENU_ENTRIES = pkgs.writeText "menu-entries.tsv" (entriesOf pkgs enabled);
        MENU_OFF = pkgs.writeText "menu-off.tsv" (offOf enabled);
      };
      text = builtins.readFile ./menu.sh;
    };
in {
  options.flake.menuEntries = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = {};
    description = ''
      What a feature adds to the menu, as functions {pkgs, lib} → list of
      { group; label; command; terminal ? false; desktop ? ""; }. `command` is
      shell; with `terminal` it runs in the menu's window and its output stays
      until Enter. `desktop` limits the entry to one XDG_CURRENT_DESKTOP. Named
      like `niriBinds`: `<feature>` or `<feature>/<what>`.
    '';
  };

  config.flake = {
    modules.nixos.menu = {
      pkgs,
      enabledFeatures,
      ...
    }: {
      environment.systemPackages = [(mkMenu pkgs enabledFeatures)];
    };

    niriBinds.menu = _: {
      "Mod+Shift+Space" = _: {
        props = {
          repeat = false;
          "hotkey-overlay-title" = "Menu of everything";
        };
        # From PATH: the menu's content depends on the host, this config
        # should not be built again for it.
        content."spawn" = "menu";
      };
    };

    featureMeta.menu = {
      requires = ["desktop"];
      kind = "gui";
      provides.systemBins = ["menu"];
    };

    # feature test: the rows. Opening the window and running an entry needs a
    # session (tried in the live sandbox, notes.md).
    featureTests.menu.testScript = ''
      rows = machine.succeed("XDG_CURRENT_DESKTOP=niri menu entries").splitlines()
      for row in rows:
          display, mode, command = row.split("\t")
          assert mode in ["open", "terminal", "install"], row
          if mode == "terminal" or command.startswith("/nix/store"):
              machine.succeed(f"test -x {command}")

      def labels(text):
          return [row.split("\x1b")[0].strip() for row in text.splitlines()]

      niri = labels("\n".join(rows))
      # Apps come from their desktop entries, hidden ones left out.
      assert "Ghostty" in niri or "Files" in niri, niri
      # A feature that is off is offered, and only there.
      assert "Install blender" in niri, niri
      assert "Install desktop" not in niri and "Install menu" not in niri, niri
      assert not any("Blender" in label for label in niri), niri
      machine.succeed("(menu nonsense 2>&1 || true) | grep -q usage")
    '';
  };
}
