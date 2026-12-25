{
  inputs,
  self,
  ...
}: let
  # Ceiling of each of the client's Chromium disk caches; see notes.md.
  cefCacheBytes = 512 * 1024 * 1024;

  # One spicetify config for both consumers below. The home-manager module
  # installs the build it describes; the Mod+S bind must launch that same
  # build. It used to launch plain `pkgs.spotify` — a different derivation, so
  # the keybind opened Spotify without the Comfy theme and without adblock.
  spiceConfig = pkgs: let
    spicePkgs = inputs.spicetify-nix.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  in {
    enable = true;
    # The client hands Chromium switches on to CEF. Wrapping the input package,
    # not the spiced result, gives both consumers the same build.
    spotifyPackage = pkgs.spotify.overrideAttrs (old: {
      postFixup =
        (old.postFixup or "")
        + ''
          wrapProgramShell $out/share/spotify/spotify \
            --add-flags --disk-cache-size=${toString cefCacheBytes}
        '';
    });
    theme = spicePkgs.themes.comfy;
    enabledExtensions = builtins.attrValues {
      inherit
        (spicePkgs.extensions)
        adblock
        keyboardShortcut
        volumePercentage
        ;
    };
    colorScheme = "Comfy";
  };
in {
  flake.niriBinds.spotify = {
    pkgs,
    lib,
  }: {
    "Mod+S" = _: {
      props."hotkey-overlay-title" = "Show/hide Spotify";
      content."spawn" = ["${lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.scratchpad}" "toggle" "^spotify$" "${lib.getExe (inputs.spicetify-nix.lib.mkSpicetify pkgs (spiceConfig pkgs))}"];
    };
  };

  # A floating popup, like the terminal it shares the show/hide behaviour with.
  flake.niriWindowRules.spotify = _: {
    matches = [{app-id = "(?i)^spotify$";}];
    open-floating = true;
    default-column-width.proportion = 0.7;
    default-window-height.proportion = 0.8;
  };

  flake.modules.homeManager.spotify = {pkgs, ...}: {
    imports = [inputs.spicetify-nix.homeManagerModules.default];

    programs.spicetify = spiceConfig pkgs;
  };

  flake.featureMeta.spotify = {
    requires = ["desktop"];
    kind = "gui";
    # spicetify-nix wraps the unfree `spotify` package into the HM profile.
    provides.userBins = ["spotify"];
  };

  # feature test: allowUnfree is already true in the outer perSystem pkgs
  # (parts.nix), so no extra module is needed.
  # A build-time check, no VM: both launchers (the profile's and the Mod+S one)
  # must pass the cache limit. `--` flags never show up in `provides`.
  flake.featureTests.spotify.extraNixosModules = [
    ({
      config,
      pkgs,
      ...
    }: {
      system.checks = [
        (pkgs.runCommand "spotify-cache-limit" {} ''
          for app in \
            ${config.home-manager.users.tester.programs.spicetify.spicedSpotify} \
            ${inputs.spicetify-nix.lib.mkSpicetify pkgs (spiceConfig pkgs)}; do
            grep -F -- '--disk-cache-size=${toString cefCacheBytes}' "$app/share/spotify/spotify" \
              || { echo "no cache limit in $app" >&2; exit 1; }
          done
          touch $out
        '')
      ];
    })
  ];
}
