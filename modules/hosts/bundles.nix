{
  config,
  lib,
  ...
}: {
  # Bundles: named groups of features (glossary: CONTEXT.md). A list in
  # features.json may contain "@<bundle>" next to feature names. Where it stands
  # decides which part it brings: `system`, one account's list, or `onDemand`.
  # So a bundle with something for an account is listed twice, and it is always
  # visible in the file which account gets it. The loader expands bundles before
  # its checks (flake.lib.expandSpec), and nothing after it knows about them.
  options.flake.bundles = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule {
      options = lib.genAttrs ["system" "user" "onDemand"] (part:
        lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          description = "Features \"@<bundle>\" stands for in ${
            if part == "user"
            then "an account's list"
            else "`${part}`"
          }.";
        });
    });
    default = {};
    description = "Named groups of features for features.json: { <bundle> = { system; user; onDemand; }; }.";
  };

  config.flake.bundles = {
    # The starting point of every machine, with or without a screen: shell, git,
    # the usual command line tools, network and one agent in the terminal (which
    # one: main-agent.nix adds it).
    base = {
      system = ["cli-tools" "nix" "sops" "tailscale"];
      user = ["fish" "git" "ssh" "local-skills"];
    };

    # A screen on top of `base`: one session, a terminal, a browser. For KDE
    # Plasma see modules/features/desktop/plasma/notes.md.
    base-desktop = {
      system = ["niri" "desktop" "fonts" "menu"];
      user = ["firefox"];
    };

    # What Wiktor's own machines with a screen have in common on top of both.
    workstation = {
      system = [
        "appimage"
        "cachix"
        "custom-scripts"
        "docker"
        "drawing"
        "firecrawl-api"
        "hardware-health"
        "home-wifi"
        "java"
        "media"
        "nodejs"
        "office"
        "openrouter-api"
        "pre-commit"
        "printing"
        "python"
        "sddm-theme"
        "ssh-server"
        "switchboard"
        "typst"
        "zram"
      ];
      user = [
        "blender"
        "brave"
        "bruno"
        "crash-report"
        "discord"
        "image-viewer"
        "localsend"
        "noctalia-plugins"
        "personal-snippets"
        "spotify"
        "ssh-personal-hosts"
        "t3code"
        "t3code-server"
        "tailnet-devices"
        "vscode"
        "wallpapers"
      ];
    };

    # Every program that can be downloaded on first start: the launcher shows
    # all of them, the disk holds none.
    catalogue = let
      offered = lib.attrNames (lib.filterAttrs (_: meta: meta.onDemand != null) config.flake.featureMeta);
      forAccount = lib.partition (f: config.flake.modules.homeManager ? ${f}) offered;
    in {
      system = forAccount.wrong;
      user = forAccount.right;
      onDemand = offered;
    };
  };
}
