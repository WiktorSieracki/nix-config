{self, ...}: {
  # Region recording, OCR and color picking, see screen-tools.sh.
  perSystem = {pkgs, ...}: {
    packages.screen-tools = pkgs.writeShellApplication {
      name = "screen-tools";
      runtimeInputs = with pkgs; [
        grim
        jq
        libnotify
        slurp
        (tesseract.override {enableLanguages = ["eng" "pol"];})
        wf-recorder
        wl-clipboard
        xdg-user-dirs
      ];
      text = builtins.readFile ./screen-tools.sh;
    };
  };

  # Under niri only: other sessions bring tools of their own for this.
  flake.menuEntries."niri/screen-tools" = {
    pkgs,
    lib,
  }: let
    entry = label: command: {
      inherit label;
      group = "Capture";
      desktop = "niri";
      command = "${lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.screen-tools} ${command}";
    };
  in [
    (entry "Record a region (again to stop)" "record")
    (entry "Copy text from the screen" "text")
    (entry "Copy a color from the screen" "color")
  ];

  flake.niriBinds."niri/screen-tools" = {
    pkgs,
    lib,
  }: let
    bind = title: command: _: {
      props = {
        repeat = false;
        "hotkey-overlay-title" = title;
      };
      content."spawn" = ["${lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.screen-tools}" command];
    };
  in {
    "Mod+R" = bind "Record a region (again to stop)" "record";
    "Mod+Y" = bind "Copy text from the screen" "text";
    "Mod+Shift+P" = bind "Copy a color from the screen" "color";
  };
}
