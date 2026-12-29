_: let
  # Community plugins this config relies on, from noctalia's plugin store. They
  # used to be installed by hand from noctalia's settings, per machine, so the
  # laptop silently lacked `file-search`. To update: bump rev and hash.
  #   file-search — `>file <name>` in the launcher
  #   mini-docker — the `plugin:mini-docker` bar slot in noctalia.nix
  #   polkit-agent — the window that asks for a password (or finger) when a
  #     program needs permission; niri has none of its own, Plasma does
  plugins = ["file-search" "mini-docker" "polkit-agent"];

  # Only the plugins in use are copied out: the whole store is 126 MiB, and
  # linking into it directly would keep all of that in the system closure.
  mkPlugins = pkgs: let
    src = pkgs.fetchFromGitHub {
      owner = "noctalia-dev";
      repo = "noctalia-plugins";
      rev = "ea21cb63d063075bc0acd72d8b946ce2c5eef00d";
      hash = "sha256-M+7SLW+wI3KvDMj8dSrW/uUmpPiYhsXA2jpbbgL5imk=";
    };
  in
    pkgs.runCommand "noctalia-plugins" {} ''
      mkdir $out
      cd ${src}
      cp -r ${toString plugins} $out/
    '';
in {
  # The file-search plugin shells out to `fd`. Without it the process never
  # starts, so no exit is reported and the launcher sits on "Searching..."
  # forever instead of showing an error.
  flake.modules.nixos.noctalia-plugins = {pkgs, ...}: {
    environment.systemPackages = [pkgs.fd];
  };

  flake.modules.homeManager.noctalia-plugins = {
    config,
    lib,
    pkgs,
    ...
  }: {
    # Linked file by file (`recursive`) so each directory stays writable for
    # the settings.json noctalia keeps there.
    xdg.configFile = lib.listToAttrs (map (name:
        lib.nameValuePair "noctalia/plugins/${name}" {
          source = "${mkPlugins pkgs}/${name}";
          recursive = true;
        })
      plugins);

    # noctalia loads only plugins flagged enabled in its runtime plugins.json.
    home.activation.enableNoctaliaPlugins = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.xdg.configHome}/noctalia/plugins.json"
      run mkdir -p "$(dirname "$f")"
      [ -s "$f" ] || run ${pkgs.coreutils}/bin/cp ${pkgs.writeText "plugins.json" ''{"version":2,"states":{},"sources":[]}''} "$f"
      run ${pkgs.coreutils}/bin/chmod u+w "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp)
      ${lib.getExe pkgs.jq} --argjson names ${lib.escapeShellArg (builtins.toJSON plugins)} '
        reduce $names[] as $n (.; .states[$n] = ((.states[$n] // {}) + {enabled: true}))
      ' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';
  };

  flake.featureMeta.noctalia-plugins = {
    requires = ["niri"];
    kind = "config";
    provides = {
      systemBins = ["fd"];
      userFiles = [
        "~/.config/noctalia/plugins/file-search/manifest.json"
        "~/.config/noctalia/plugins/file-search/LauncherProvider.qml"
        "~/.config/noctalia/plugins/mini-docker/manifest.json"
        "~/.config/noctalia/plugins/mini-docker/BarWidget.qml"
        "~/.config/noctalia/plugins/polkit-agent/manifest.json"
        "~/.config/noctalia/plugins/polkit-agent/PolkitWindow.qml"
      ];
    };
  };

  # feature test: noctalia itself can't run headless here, so this guards what
  # it reads: the enabled flags, a writable plugin directory, and that a
  # hand-installed copy is replaced without losing its settings.
  flake.featureTests.noctalia-plugins = {
    testScript = ''
      base = "/home/tester/.config/noctalia"
      for name in ["file-search", "mini-docker", "polkit-agent"]:
          machine.succeed(f"jq -e '.states.\"{name}\".enabled == true' {base}/plugins.json")
          machine.succeed(f"su - tester -c 'echo {{}} > {base}/plugins/{name}/settings.json'")

      # The state both real machines start from: regular files put there by
      # noctalia's own installer, and the plugin switched off or unknown.
      manifest = f"{base}/plugins/file-search/manifest.json"
      machine.succeed(f"su - tester -c 'rm {manifest} && echo old > {manifest}'")
      machine.succeed(f"su - tester -c 'echo \"{{}}\" > {base}/plugins.json'")
      machine.succeed("systemctl restart home-manager-tester.service")
      machine.succeed(f"jq -e '.id == \"file-search\"' {manifest}")
      machine.succeed(f"jq -e '.states.\"file-search\".enabled == true' {base}/plugins.json")
      machine.succeed(f"test -f {base}/plugins/file-search/settings.json")
    '';
    extraNixosModules = [
      ({pkgs, ...}: {environment.systemPackages = [pkgs.jq];})
    ];
  };
}
