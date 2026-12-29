{
  description = "Nix configuration for my machines";

  # Deliberately no `nixConfig` here. A flake's nixConfig is only honored when
  # the caller passes `--accept-flake-config` (or has the exact value string
  # already saved in ~/.local/share/nix/trusted-settings.json) -- being a
  # trusted user is not enough, because non-interactively Nix has nobody to ask.
  # So every local `nh os switch` printed two "ignoring untrusted flake
  # configuration setting" warnings for a list the host already had anyway.
  #
  # The substituters live in exactly the places that can actually honor them:
  #   - installed hosts + the ISO: nix.settings in the `nix` and `cachix`
  #     features (the ISO enables `nix`, so its image carries all four caches --
  #     `nix eval .#nixosConfigurations.iso.config.nix.settings.substituters`).
  #   - CI: extra_nix_config in .github/workflows/*.yaml.

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    systems.url = "github:nix-systems/default-linux";

    # Temporary: the last nixpkgs we ran that still ships noctalia-shell v4.
    # Unstable removed it on 2026-10-22, which broke every host with niri. Pinned
    # by commit, not by branch, so the weekly update cannot move it. Drop it with
    # the move to noctalia v5:
    # https://github.com/WiktorSieracki/nix-config/issues/87
    nixpkgs-noctalia.url = "github:nixos/nixpkgs/151fa4e8ddfdd8dd25d945ad94ed54a13de9f6e4";

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    import-tree.url = "github:vic/import-tree";

    wrapper-modules = {
      url = "github:BirdeeHub/nix-wrapper-modules";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # KDE settings from home-manager, for the `plasma` session.
    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    firefox-addons = {
      url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Declarative partitioning for the `vpsNixos` host, which is installed
    # remotely with nixos-anywhere (it formats the disk from this layout).
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Prebuilt, weekly-refreshed nix-index database (for nix-index's fish
    # command-not-found and `comma`), so nothing has to run `nix-index` locally.
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix4vscode = {
      url = "github:nix-community/nix4vscode";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # llm-agents deliberately does NOT follow our nixpkgs: upstream pushes CI
    # builds to its binary cache (cache.numtide.com) built against THEIR locked
    # nixpkgs. A `follows` would change every hash and force local Rust/Go
    # compiles on each nixpkgs bump. Costs a second nixpkgs eval; buys binary
    # downloads.
    llm-agents.url = "github:numtide/llm-agents.nix";

    # trycua/cua monorepo; the `cua-driver` feature uses its `cua-driver`
    # package and skill pack. No `follows`: upstream pins the nixpkgs and crane
    # toolchain its CI tests the driver against. Bump with
    # `nix flake update cua`.
    cua.url = "github:trycua/cua";

    # Agent skill source, consumed as a raw file tree (flake = false) by the
    # `mattpocock-skills` feature, which links each skill folder into every
    # agent's skill root (~/.claude, ~/.agents, ~/.gemini).
    # Bump with `nix flake update mattpocock-skills`.
    mattpocock-skills = {
      url = "github:mattpocock/skills";
      flake = false;
    };

    # Cursor's plugin monorepo; only `pstack/` is consumed, by the `pstack`
    # feature. Bump with `nix flake update cursor-plugins`.
    cursor-plugins = {
      url = "github:cursor/plugins";
      flake = false;
    };
  };

  outputs = inputs: inputs.flake-parts.lib.mkFlake {inherit inputs;} (inputs.import-tree ./modules);
}
