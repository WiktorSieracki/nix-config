{inputs, ...}: let
  # Every top-level nixpkgs package as attr <TAB> pname <TAB> description: what
  # `nix search nixpkgs` reads, evaluated once per nixpkgs instead of at the
  # prompt. Package sets become {}, which keeps `nix search` out of them and
  # halves the evaluation (9 s, 2.2 GB).
  packageListFor = pkgs:
    pkgs.runCommand "nixpkgs-package-list.tsv" {
      nativeBuildInputs = [pkgs.jq];
      meta.license = pkgs.lib.licenses.mit; # the descriptions are nixpkgs' own
      topLevel = ''
        {
          legacyPackages.system = builtins.mapAttrs
            (_: p: if p.type or null == "derivation" then p else {})
            (import ${inputs.nixpkgs} {
              system = "${pkgs.stdenv.hostPlatform.system}";
              config = {};
              overlays = [];
            });
        }
      '';
      passAsFile = ["topLevel"];
    } ''
      set -o pipefail
      export HOME=$TMPDIR NIX_STATE_DIR=$TMPDIR/nix
      ${pkgs.nix}/bin/nix --extra-experimental-features "nix-command flakes" --store dummy:// \
        search --offline --quiet --json -f "$topLevelPath" "" . |
        jq -r '
          to_entries[]
          | [(.key | ltrimstr("legacyPackages.system.")), .value.pname,
             (.value.description | gsub("\\s+"; " "))]
          | @tsv
        ' > $out
    '';

  # Built from arguments so the feature test can run it against stub data.
  mkCommandNotFound = {
    pkgs,
    nixIndex,
    packageList ? packageListFor pkgs,
  }:
    pkgs.writeShellApplication {
      name = "fish-command-not-found";
      runtimeInputs = [
        nixIndex
        pkgs.coreutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.gnused
      ];
      runtimeEnv.PACKAGE_LIST = packageList;
      text = builtins.readFile ./command-not-found.sh;
    };
in {
  flake.modules = {
    nixos.fish = {
      config,
      pkgs,
      ...
    }: {
      programs.fish.enable = true;

      # The package (with its prebuilt database) comes from the `nix` feature's
      # nix-index-database module where that is enabled.
      programs.nix-index = {
        enable = true;
        # Replaced below: upstream's hook prints nothing useful for a command no
        # package ships verbatim, and suggests `nix-env -iA`.
        enableFishIntegration = false;
      };
      programs.fish.interactiveShellInit = let
        commandNotFound = mkCommandNotFound {
          inherit pkgs;
          # Only /bin is ever looked up here, and the small database holds just
          # that: 20 ms instead of over a second. `nix-locate` keeps the full one.
          nixIndex =
            if config.programs.nix-index-database.enable or false
            then (import inputs.nix-index-database {inherit pkgs;}).nix-index-with-small-db
            else config.programs.nix-index.package;
        };
      in ''
        function fish_command_not_found
            ${commandNotFound}/bin/fish-command-not-found $argv
        end
      '';

      # NOTE: the login shell is NOT set here. Which account uses fish as its
      # shell is identity data — it lives in flake.meta.users.<login>.shell and
      # the host loader (mkHostUser) applies it. This module only provides fish.
    };

    homeManager.fish = {
      pkgs,
      lib,
      ...
    }: {
      # fish-ssh-agent (below) starts the agent by redirecting into $SSH_ENV,
      # which defaults to ~/.ssh/environment, then chmod-ing and sourcing it.
      # On a home that has never had an ssh key -- the installer ISO, a fresh
      # install, any new user -- ~/.ssh does not exist, so all three steps fail
      # and every single login opens with four lines of error. Create the
      # directory so the plugin has somewhere to write.
      home.activation.ensureSshDir = lib.hm.dag.entryAfter ["writeBoundary"] ''
        run mkdir -p -m 700 "$HOME/.ssh"
      '';

      programs = {
        direnv = {
          enable = true;
          enableFishIntegration = true;
          nix-direnv.enable = true;
        };
      };

      programs.fish = {
        enable = true;

        shellAliases = {
          npx = "pnpx";
          npm = "pnpm";
          # An alias is a function, so a plain "npm" would be the alias above.
          nnpm = "command npm";
          nnpx = "command npx";
        };

        plugins = [
          {
            name = "z";
            src = pkgs.fishPlugins.z.src;
          }
          {
            name = "fish-ssh-agent";
            src = pkgs.fetchFromGitHub {
              owner = "danhper";
              repo = "fish-ssh-agent";
              rev = "f10d95775352931796fd17f54e6bf2f910163d1b";
              sha256 = "cFroQ7PSBZ5BhXzZEKTKHnEAuEu8W9rFrGZAb8vTgIE=";
            };
          }
        ];
      };
    };
  };

  # Free text only, but every machine would otherwise evaluate nixpkgs for it.
  flake.cachePackages.nixpkgs-package-list = packageListFor;

  # Fish shell: system-level programs.fish.enable + a command-not-found handler,
  # HM direnv + plugins. Login-shell assignment lives in flake.meta.users.
  flake.featureMeta.fish = {
    requires = [];
    kind = "config";
    provides = {
      systemBins = ["fish"];
      userBins = ["direnv"];
    };
  };

  # feature test: shell *assignment* is the loader's job — asserted by the
  # host-users mechanism check, not here. `provides` covers the rest.
  flake.featureTests.fish = {
    extraNixosModules = [
      ({
        pkgs,
        extendModules,
        ...
      }: let
        # The same machine plus what the `nix` feature brings. Only its fish
        # init is evaluated and built, not a second system.
        withDatabase = extendModules {
          modules = [inputs.nix-index-database.nixosModules.nix-index];
        };
        stubLocate = pkgs.writeShellScriptBin "nix-locate" ''
          case "$*" in
            */bin/exactcmd*) printf '%s\n' tests.exactcmd.out neo-exactcmd.out exactcmd.out ;;
          esac
        '';
        stubList = pkgs.writeText "stub-package-list.tsv" (
          pkgs.lib.concatMapStrings (row: pkgs.lib.concatStringsSep "\t" row + "\n") [
            ["lazyhetzner" "lazyhetzner" "TUI"]
            ["fakecloud" "fakecloud" "CLI for Hetzner Cloud"]
            ["renamed_1" "Pname.Only" "A c++ [tool]"]
          ]
        );
      in {
        # The real wiring (fish -> handler) gets the stub nix-locate...
        programs.nix-index.package = stubLocate;
        environment.etc."fish-init-with-database".text =
          withDatabase.config.programs.fish.interactiveShellInit;
        # ...and the search branch, on a stub package list, runs directly.
        environment.systemPackages =
          # What the npm aliases lead to: each says its own name.
          map (name: pkgs.writeShellScriptBin name ''echo "${name} $*"'') ["npm" "npx" "pnpm" "pnpx"]
          ++ [
            (pkgs.writeShellScriptBin "fakecloud" "")
            (mkCommandNotFound {
              inherit pkgs;
              nixIndex = stubLocate;
              packageList = stubList;
            })
          ];
      })
    ];
    testScript = ''
      # npm and npx mean pnpm; nnpm and nnpx are the way to the real ones.
      for alias, command in [("npm", "pnpm"), ("npx", "pnpx"), ("nnpm", "npm"), ("nnpx", "npx")]:
          out = machine.succeed(f"su - tester -c \"fish -ic '{alias} --version'\"")
          assert out.splitlines()[-1] == f"{command} --version", (alias, out)

      def in_tty(command):
          return machine.succeed(f"script -qc '{command}' /dev/null 2>&1 || true")

      # Exact match, through fish itself: shortest top-level attr first, no
      # sub-attrs, no `nix-env -iA`.
      out = machine.succeed("su - tester -c \"script -qc 'fish -ic exactcmd' /dev/null\" 2>&1 || true")
      assert "exactcmd: command not found" in out, out
      assert "nix shell nixpkgs#exactcmd -c exactcmd" in out, out
      assert out.index("nixpkgs#exactcmd") < out.index("nixpkgs#neo-exactcmd"), out
      assert "tests.exactcmd" not in out and "nix-env" not in out, out

      # With the nix-index-database module the handler gets the small database
      # (the full one costs a second per typo), and finds a real package in it.
      handler = machine.succeed(
          "grep -o '/nix/store/[^ ]*/bin/fish-command-not-found' /etc/fish-init-with-database"
      ).strip()
      machine.succeed(f"grep -q -- '-nix-index-with-small-db-' {handler}")
      out = in_tty(f"{handler} cowsay")
      assert "nix shell nixpkgs#cowsay -c cowsay" in out, out

      # Description search: the installed command leads.
      out = in_tty("fish-command-not-found hetzner")
      assert "Installed, did you mean:" in out, out
      assert "fakecloud" in out and "nix shell nixpkgs#lazyhetzner" in out, out
      assert out.index("fakecloud") < out.index("lazyhetzner"), out

      # Like `nix search`: any case, pname too, and special characters are text.
      for word in ["HETZNER", "pname.only", "c++", "[tool]"]:
          out = in_tty(f"fish-command-not-found \"{word}\"")
          assert "nix shell nixpkgs#" in out, (word, out)
      out = in_tty("fish-command-not-found pnameXonly")
      assert "nixpkgs#" not in out, out

      # The real list, made from the pinned nixpkgs: whole, without package sets,
      # and it needs no nix, network or writable home.
      package_list = machine.succeed(f"sed -n 's/^PACKAGE_LIST=//p' {handler}").strip()
      assert int(machine.succeed(f"wc -l < {package_list}")) > 20000
      machine.fail(f"cut -f1 {package_list} | grep -F .")
      out = in_tty(f"env HOME=/proc unshare -n {handler} hetzner")
      assert "nix shell nixpkgs#hcloud" in out, out

      # No match anywhere: nothing but the plain message.
      out = in_tty("fish-command-not-found nosuchcmdzz")
      assert out.strip() == "nosuchcmdzz: command not found", out

      # Outside a terminal (pipes, scripts): plain message, instantly.
      status, out = machine.execute("fish-command-not-found exactcmd 2>&1 | cat")
      assert status == 127 and out.strip() == "exactcmd: command not found", (status, out)
    '';
  };
}
