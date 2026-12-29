{
  lib,
  config,
  inputs,
  ...
}: {
  # Programs on demand (glossary: CONTEXT.md). A host lists a feature under
  # `onDemand` in features.json, and the feature's package is replaced by a stub
  # with the same commands, launcher entry and icon. The first start downloads the
  # package this flake pins; the rest of the feature (settings, `requires`, its
  # feature test) does not change.
  #
  # A feature opts in twice: `featureMeta.<name>.onDemand` describes the launcher
  # entries (none for terminal programs), and its module passes the package through the `onDemand` argument:
  #   home.packages = [(onDemand "blender" pkgs.blender)];
  options.flake = {
    onDemandLib = lib.mkOption {
      type = lib.types.attrsOf lib.types.raw;
      default = {};
      description = "Helpers for programs on demand (moduleArg, tidyUp, runner, mkStub).";
    };
    onDemandPackages = lib.mkOption {
      type = lib.types.lazyAttrsOf lib.types.raw;
      default = {};
      description = "What each host downloads on first start: { <host>.<feature> = package; }. CI reports from it what no cache has.";
    };
  };

  config.flake = {
    onDemandLib = rec {
      # Provides the `onDemand` argument: feature name → package → package.
      # `deferred` is the host's list; everything else stays installed.
      moduleArg = deferred: {pkgs, ...}: {
        _module.args.onDemand = name: package:
          if builtins.elem name deferred
          then let
            meta = config.flake.featureMeta.${name};
          in
            mkStub pkgs {
              feature = name;
              inherit (meta.onDemand) entries;
              commands = lib.unique (meta.provides.userBins ++ meta.provides.systemBins ++ meta.onDemand.commands);
            }
            package
          else package;
      };

      # Home-manager part: forget programs nobody opened for a month. The links
      # are GC roots, so the next `nh clean` then frees the space. The runner
      # touches a link on every start, hence age by modification time.
      tidyUp = {
        systemd.user.tmpfiles.rules = ["d %S/on-demand 0755 - - m:30d"];
      };

      runner = pkgs:
        pkgs.writeShellApplication {
          name = "on-demand-run";
          runtimeInputs = with pkgs; [coreutils curl gawk gnugrep gnused libnotify util-linux];
          text = builtins.readFile ./on-demand-run.sh;
        };

      mkStub = pkgs: {
        feature,
        entries,
        commands,
      }: package: let
        main = lib.head commands;
        label =
          if entries == []
          then feature
          else (lib.head entries).desktopName;

        # Installed under the name the real package uses, so bars that look an
        # icon up by window class find it too.
        iconName = icon:
          if builtins.isString icon
          then icon
          else lib.removeSuffix ".png" icon.name;
        installIcon = icon:
          if builtins.isString icon
          then "install -Dm444 ${pkgs.papirus-icon-theme}/share/icons/Papirus/64x64/apps/${icon}.svg $out/share/icons/hicolor/scalable/apps/${icon}.svg"
          else "install -Dm444 ${pkgs.fetchurl icon} $out/share/icons/hicolor/256x256/apps/${icon.name}";
        desktopItem = entry:
          pkgs.makeDesktopItem ({
              name = main;
              exec = "${main} %U";
            }
            // entry
            // {icon = iconName entry.icon;});

        bin = lib.getBin package;
        out = builtins.unsafeDiscardStringContext bin.outPath;
        # The stub refers to the *recipe* of the package, not to the package:
        # about 15 MiB of .drv files, mostly shared between stubs. With the
        # recipe at hand Nix downloads what a cache has and puts the rest (our
        # own wrappers) together locally.
        # PATH: programs that start their own siblings (latexmk → pdflatex) get
        # the real ones, also those that have no stub.
        stub = command:
          pkgs.writeShellScript command ''
            exec ${lib.getExe (runner pkgs)} \
              --name ${lib.escapeShellArg label} \
              --icon ${
              if entries == []
              then "system-software-install"
              else lib.escapeShellArg (iconName (lib.head entries).icon)
            } \
              --root ${lib.escapeShellArg feature} \
              --drv ${builtins.unsafeDiscardOutputDependency package.drvPath} \
              --output ${bin.outputName} \
              --out ${out} \
              -- env PATH=${out}/bin:"$PATH" ${out}/bin/${command} "$@"
          '';
      in
        pkgs.runCommand "${feature}-on-demand" {
          passthru.onDemand = {inherit feature package;};
          meta.mainProgram = main;
        } ''
          mkdir -p $out/bin
          ${lib.concatMapStringsSep "\n" (c: "ln -s ${stub c} $out/bin/${lib.escapeShellArg c}") commands}
          ${lib.concatMapStringsSep "\n" (e: ''
              install -Dm444 -t $out/share/applications ${desktopItem e}/share/applications/*
              ${installIcon e.icon}
            '')
            entries}
        '';
    };

    onDemandPackages = lib.mapAttrs (
      host: spec: let
        system = config.flake.nixosConfigurations.${host}.config;
        installed =
          system.environment.systemPackages
          ++ lib.concatMap (u: u.home.packages) (lib.attrValues system.home-manager.users);
        found =
          lib.listToAttrs (map (p: lib.nameValuePair p.onDemand.feature p.onDemand.package)
            (lib.filter (p: p ? onDemand) installed));
        # Declared, but the module never calls `onDemand`: the package would
        # silently stay installed.
        ignored = lib.subtractLists (lib.attrNames found) spec.onDemand;
      in
        lib.throwIf (ignored != [])
        "features on demand on ${host} do not pass their package through the `onDemand` argument: ${lib.concatStringsSep ", " ignored}"
        found
    ) (lib.filterAttrs (_: spec: spec.onDemand != []) config.flake.hostSpecs);
  };

  config.perSystem = {pkgs, ...}: {
    checks = {
      # Mechanism test: download on first start, no download on the second, a
      # clear message without a network, and the month of protection from GC.
      #
      # It drives the runner directly, not a stub: a NixOS image or test VM with
      # a stub in it cannot be built. Its closure info would need the *outputs*
      # of every recipe the stub refers to, down to the bootstrap compiler.
      on-demand = pkgs.testers.runNixOSTest {
        name = "on-demand-mechanism";
        nodes.machine = {
          imports = [
            config.flake.modules.nixos.nixos # Core floor
            inputs.home-manager.nixosModules.home-manager
            {
              home-manager = {
                backupFileExtension = "hm-bak";
                useGlobalPkgs = true;
                useUserPackages = true;
              };
            }
            (config.flake.lib.mkHostUser {
              login = "tester";
              userMeta.fullName = "Test User";
              hmModules = [config.flake.onDemandLib.tidyUp];
            })
          ];
          users.users.tester.linger = true;
          environment = {
            systemPackages = [
              (pkgs.writeShellScriptBin "hello-on-demand" ''
                exec ${lib.getExe (config.flake.onDemandLib.runner pkgs)} --name Hello --icon hello \
                  --root hello --drv "$(</etc/hello.drv)" --output out --out "$(</etc/hello.out)" \
                  -- "$(</etc/hello.out)/bin/hello" "$@"
              '')
            ];
            # The program itself, instantiated and built inside the VM.
            etc."hello.nix".text = ''
              derivation {
                name = "hello";
                system = "x86_64-linux";
                builder = builtins.storePath "${pkgs.runtimeShell}";
                PATH = "''${builtins.storePath "${pkgs.coreutils}"}/bin";
                # The test decides whether building works, to see a failure reported.
                args = ["-c" "test -e /etc/buildable || exit 1; mkdir -p $out/bin; printf '#!${pkgs.runtimeShell}\\necho hello $*\\n' > $out/bin/hello; chmod +x $out/bin/hello"];
              }
            '';
          };
          nix.settings = {
            substituters = lib.mkForce ["file:///var/cache/programs"];
            require-sigs = false;
            extra-sandbox-paths = ["/etc/buildable?"];
          };
        };
        testScript = ''
          link = "/home/tester/.local/state/on-demand/hello"
          online = "ON_DEMAND_PROBE_URL=file:///var/cache/programs/nix-cache-info "

          def start(env=""):
              return f"su - tester -c '{env}hello-on-demand you' 2>&1"

          machine.wait_for_unit("multi-user.target")
          machine.wait_for_unit("home-manager-tester.service")
          machine.succeed("nix-instantiate /etc/hello.nix --add-root /root/recipe | xargs readlink > /etc/hello.drv")
          machine.succeed("touch /etc/buildable")
          program = machine.succeed("nix-store --realise $(cat /etc/hello.drv) | tee /etc/hello.out").strip()
          machine.succeed(f"nix --extra-experimental-features nix-command copy --to file:///var/cache/programs {program}")
          machine.succeed(f"nix-store --delete {program}")
          machine.fail(f"test -e {program}")

          with subtest("Without a network it says why it does not start"):
              output = machine.fail(start())
              assert "no connection" in output, output

          with subtest("The first start downloads, then runs with its arguments"):
              output = machine.succeed(start(online))
              assert "Downloading" in output and "hello you" in output, output

          with subtest("The second start needs no network and says nothing"):
              output = machine.succeed(start())
              assert output.strip() == "hello you", output

          with subtest("An opened program survives garbage collection for a month"):
              tidy = "systemctl --user --machine=tester@ start --wait systemd-tmpfiles-clean.service"
              machine.wait_for_unit("default.target", "tester")
              machine.succeed(f"touch -h -d '20 days ago' {link}", tidy)
              machine.succeed("nix-store --gc", f"test -e {program}")
              machine.succeed(start())  # a start renews the month
              machine.succeed(f"test $(stat -c %Y {link}) -gt $(date -d '1 day ago' +%s)")
              machine.succeed(f"touch -h -d '40 days ago' {link}", tidy)
              machine.fail(f"test -L {link}")

          with subtest("A failed download is reported, not swallowed"):
              machine.succeed(f"nix-store --delete {program}", "rm -r /etc/buildable /var/cache/programs/*.narinfo")
              machine.succeed("rm -rf /root/.cache/nix")
              output = machine.fail(start(online))
              assert "Could not be prepared" in output and "hello.drv" in output, output
        '';
      };

      # What the launcher shows before the first start.
      on-demand-stub = let
        stub =
          config.flake.onDemandLib.mkStub pkgs {
            feature = "hello";
            entries = [
              {
                icon = "blender";
                desktopName = "Hello";
              }
            ];
            commands = ["hello"];
          }
          pkgs.hello;
      in
        pkgs.runCommand "on-demand-stub-ok" {} ''
          grep -qx Name=Hello ${stub}/share/applications/hello.desktop
          grep -qx 'Exec=hello %U' ${stub}/share/applications/hello.desktop
          test -s ${stub}/share/icons/hicolor/scalable/apps/blender.svg
          test -x ${stub}/bin/hello
          touch $out
        '';

      # The loader refuses what cannot work, instead of leaving it to a user to
      # notice that nothing was saved or that a service is gone.
      on-demand-eval = let
        accepts = onDemand:
          (builtins.tryEval (builtins.length (config.flake.lib.loadHost config {
            system = ["niri" "desktop" "nix" "docker"];
            users.wiktor = ["lmms"];
            inherit onDemand;
          })))
          .success;
        wrong = lib.filter (c: accepts c.list != c.ok) [
          {
            list = ["lmms"];
            ok = true;
          }
          # a service
          {
            list = ["docker"];
            ok = false;
          }
          # not enabled on the host
          {
            list = ["blender"];
            ok = false;
          }
          # not a feature
          {
            list = ["blendr"];
            ok = false;
          }
        ];
      in
        lib.throwIf (wrong != []) "loadHost misjudged onDemand lists: ${builtins.toJSON wrong}"
        (pkgs.runCommand "on-demand-eval-ok" {} "echo ok > $out");
    };
  };
}
