{inputs, ...}: {
  # Each shows what it is going to do and asks first.
  flake.menuEntries.nix = {
    pkgs,
    lib,
  }: let
    entry = label: command: {
      inherit label command;
      group = "System";
      terminal = true;
    };
    flake = ''"''${NH_FLAKE:-$HOME/.config/nix-config}"'';
    rollBack = pkgs.writeShellApplication {
      name = "roll-back";
      runtimeInputs = [pkgs.jq];
      text = builtins.readFile ./roll-back.sh;
    };
  in [
    (entry "Update this machine from GitHub" "git -C ${flake} pull --ff-only && nh os switch --ask ${flake}")
    (entry "Apply local changes to nix-config" "nh os switch --ask ${flake}")
    (entry "Roll back to the previous version" (lib.getExe rollBack))
    (entry "Clean up old versions and free space" "nh clean all --keep-since 14d --keep 5 --ask")
  ];

  flake.modules.nixos.nix = {
    pkgs,
    lib,
    ...
  }: {
    # Prebuilt nix-index database: enables nix-index (fish's command-not-found
    # hook) with it, and `comma` wrapped to use it — no local `nix-index` run.
    imports = [inputs.nix-index-database.nixosModules.nix-index];
    programs.nix-index-database.comma.enable = true;

    # A default: hosts from mkSystems get ready-made pkgs that already allow it.
    nixpkgs.config = lib.mkDefault {allowUnfree = true;};
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Remote deploys between the machines of this fleet (`nh os switch/test
    # --target-host`) copy locally-built, *unsigned* store paths over SSH.
    # The receiving daemon rejects those unless the SSH user is trusted, so
    # without this a deploy dies with "lacks a signature by a trusted key".
    # @wheel is the admin group here (sudo is already passwordless for it in
    # the core floor), so this grants no privilege it didn't already have.
    nix.settings.trusted-users = ["root" "@wheel"];
    # Periodic store deduplication (hardlinks identical files; default 03:45
    # daily). Deliberately a timer, not auto-optimise-store = true — the
    # per-build variant slows builds and has a history of hardlink races.
    nix.optimise.automatic = true;
    # Periodic GC so the store and generation list stop growing until pruned
    # by hand: weekly `nh clean all` (nh-clean.timer, Persistent). Keeps every
    # generation from the last 14 days and never fewer than 5. Use instead of
    # nix.gc.automatic (the nh module warns if both are on). `flake` stays
    # unset: NH_FLAKE is per-user, see the home-manager part below.
    programs.nh = {
      enable = true;
      clean = {
        enable = true;
        extraArgs = "--keep-since 14d --keep 5";
      };
    };
    nix.settings.substituters = [
      "https://cache.nixos.org"
      "https://nix-community.cachix.org"
      # upstream CI cache for the llm-agents flake input — only hit because
      # that input doesn't `follows` our nixpkgs
      "https://cache.numtide.com"
    ];
    nix.settings.trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];

    environment.systemPackages = with pkgs; [
      # The repo's formatter (checks.formatting); no second formatter.
      alejandra
      nixd
      nix-search-cli
      # nh itself comes from programs.nh above; comma from nix-index-database.
      manix
    ];

    environment.sessionVariables = {
      # Lets ad-hoc `nix shell/run nixpkgs#pkg --impure` and legacy
      # nix-shell/nix-env (impure by default already) pick up unfree
      # packages too; system builds already get allowUnfree via the
      # config above.
      NIXPKGS_ALLOW_UNFREE = "1";
    };
  };

  # NH_FLAKE/FLAKE live in the always-on home-manager floor, not in the NixOS
  # part above: every account keeps its *own* checkout of this repo under
  # ~/.config/nix-config (homes are 700, so one account can't reach
  # another's copy). A system-wide value would hardcode one login's home and
  # point every other account at a directory it cannot read.
  flake.modules.homeManager.homeManager = {config, ...}: {
    home.sessionVariables = {
      NH_FLAKE = "${config.home.homeDirectory}/.config/nix-config";
      FLAKE = "${config.home.homeDirectory}/.config/nix-config";
    };
  };

  # Nix daemon config + dev toolchain (alejandra, nixd, nh, manix, comma…).
  # kind `config`: the feature mainly sets nix.settings; the installed CLIs
  # are a bonus. No user-level deps.
  flake.featureMeta.nix = {
    requires = [];
    kind = "config";
    provides = {
      systemBins = ["alejandra" "nh" "," "nix-locate"];
      units = ["nix-optimise.timer" "nh-clean.timer"];
    };
  };

  # feature test: confirm key dev tools installed by this feature are on PATH.
  # nixpkgs.config in nixosTest is read-only (pkgs are pre-evaluated and
  # passed in), so we force-override it in extraNixosModules to avoid the
  # "defined multiple times" error from the allowUnfree setting in the module.
  flake.featureTests.nix = {
    extraNixosModules = [
      ({lib, ...}: {nixpkgs.config = lib.mkForce {allowUnfree = true;};})
    ];
    testScript = ''
      machine.succeed("alejandra --version")
      machine.succeed("nh --version")
      # nix-locate must find the prebuilt database without a local index run.
      machine.succeed("nix-locate --minimal --whole-name bin/alejandra | grep -q alejandra")
      # trusted-users must include @wheel, or remote deploys from a sibling
      # machine fail on unsigned store paths (see the setting's comment).
      machine.succeed("nix config show | grep -E '^trusted-users =.*@wheel'")
    '';
  };
}
