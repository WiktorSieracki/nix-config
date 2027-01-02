{
  config,
  lib,
  inputs,
  ...
}: {
  # Declare the custom freeform flake outputs so multiple feature modules can
  # contribute to them (otherwise flake-parts rejects >1 definition as
  # "defined multiple times" — same reason niri-binds.nix declares niriBinds).
  options.flake = {
    # Typed (not `anything`) so a typo'd field or kind fails at eval instead of
    # silently weakening the rigor obligations feature-coverage derives from it.
    featureMeta = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          requires = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            description = "Features this feature depends on; the host loader hard-fails unless they are enabled too.";
          };
          kind = lib.mkOption {
            type = lib.types.enum ["config" "cli" "service" "gui"];
            description = "What the feature is; sets the rigor level (which `provides` it must declare).";
          };
          conflicts = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            description = "Features that may not be enabled in the same scope as this one (e.g. two skill sets shipping the same skill name); the host loader hard-fails. Declaring it on either side is enough.";
          };
          session = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "A graphical session the greeter can start. A host with `desktop` needs at least one.";
          };
          runtimeUntestable = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Runtime can't be reached from a VM (hardware/secrets); the feature test only guards eval + boot.";
          };
          onDemand = lib.mkOption {
            default = null;
            description = "Set when the feature's package may be downloaded on first start: what the launcher shows until then (see modules/on-demand).";
            type = lib.types.nullOr (lib.types.submodule {
              options = {
                entries = lib.mkOption {
                  type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
                  default = [];
                  description = "Launcher entries: makeDesktopItem arguments (`desktopName` is required; copy them from the package's own entries), with `icon` the name of a Papirus app icon or fetchurl arguments ({ url; name; hash; }) of a png. None for a terminal program.";
                };
                commands = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "Commands to offer besides provides.userBins/systemBins, which are always there.";
                };
              };
            });
          };
          # The `provides` vocabulary — the declarative half of a feature test.
          # Each key maps a thing the feature puts on the system to the
          # assertion mkFeatureTest generates for it. Adding a kind of evidence
          # means adding an option here and its assertion line in mkFeatureTest.
          provides = lib.mkOption {
            default = {};
            description = "What the feature puts on the system; mkFeatureTest turns each entry into an assertion.";
            type = lib.types.submodule {
              options = {
                systemBins = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "Binaries in the system profile → command -v.";
                };
                userBins = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "Binaries in the tester's HM profile → su - tester -c 'command -v'.";
                };
                units = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "systemd system units → wait_for_unit.";
                };
                userUnits = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "systemd user units of the tester account → wait_for_unit(unit, \"tester\"); the account lingers, which stands in for a login.";
                };
                ports = lib.mkOption {
                  type = lib.types.listOf lib.types.port;
                  default = [];
                  description = "TCP ports something listens on → wait_for_open_port.";
                };
                files = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "Paths that must exist (root's view) → test -e. Anything outside /etc and /run/current-system needs a booted VM.";
                };
                userFiles = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "Paths home-manager links into the tester's home (written `~/…`) → test -e. A file some program writes at runtime belongs in testScript.";
                };
              };
            };
          };
        };
      });
      default = {};
      description = "Per-feature metadata: { <feature> = { requires; kind; provides?; }; }.";
    };
    featureTests = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          testScript = lib.mkOption {
            type = lib.types.lines;
            default = "";
            description = "Assertions a `provides` declaration can't express; appended after the generated ones.";
          };
          extraNixosModules = lib.mkOption {
            type = lib.types.listOf lib.types.raw;
            default = [];
            description = "Extra NixOS modules merged into the test VM.";
          };
          extraHmModules = lib.mkOption {
            type = lib.types.listOf lib.types.raw;
            default = [];
            description = "Extra home-manager modules merged into the tester's HM (e.g. stub secret-backed config).";
          };
          launch = lib.mkOption {
            default = null;
            description = "Opt-in for GUI apps used every day: the VM starts the app in a headless compositor and waits for its window, which has to outlive the process that started the app.";
            type = lib.types.nullOr (lib.types.submodule {
              options = {
                command = lib.mkOption {
                  type = lib.types.str;
                  description = "What to start, as the tester account.";
                };
                window = lib.mkOption {
                  type = lib.types.str;
                  description = "The window's app_id (or class, under XWayland), exactly.";
                };
              };
            });
          };
        };
      });
      default = {};
      description = "Per-feature feature-test specs: { <feature> = { testScript?; extraNixosModules?; extraHmModules?; launch?; }; }.";
    };
    # Every host's features.json spec, keyed by host name. Read by the CI check
    # set below: a feature no host enables keeps its feature test (buildable as
    # checks.<system>.feature-<name>, still audited by feature-coverage), but CI
    # stops booting a VM for it on every push to main.
    hostSpecs = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          system = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
          };
          users = lib.mkOption {
            type = lib.types.attrsOf (lib.types.listOf lib.types.str);
            default = {};
          };
          onDemand = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
          };
        };
      });
      default = {};
      # Readers see features only, never "@<bundle>".
      apply = lib.mapAttrs (_: config.flake.lib.expandSpec);
      description = "Per-host feature specs ({ system; users.<login>; onDemand; }), as passed to loadHost.";
    };
    featureTestLib = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = {};
      description = "Feature-test harness helpers (e.g. mkFeatureTest).";
    };
  };

  # Having an `options` block forces all settings under an explicit `config`.
  config = {
    # mkFeatureTest — builds a Tier-1 feature test at the cheapest level that can
    # prove what the feature declares:
    #   build   only binaries and files: build the machine and look for them.
    #   boot    units, ports or a testScript: a headless `nixosTest`.
    #   launch  opt-in (`launch`): boot, and the app has to open its window.
    # The level is derived, never declared. In all three the machine is the
    # same: the `core` floor (flake.modules.nixos.nixos) + the feature under test + the
    # transitive closure of its `requires` (read from flake.featureMeta). It
    # contains *nothing else*, so a passing feature test proves the feature is
    # self-sufficient given its declared deps.
    #
    # Feature files DON'T call this directly — they register a feature-test spec
    # under `flake.featureTests.<name>` (a multi-writer freeform attr, like
    # niriBinds) and the central perSystem below turns each into
    # `checks.feature-<name>`. This keeps the test set introspectable so
    # `feature-coverage` can audit it.
    #
    # Lives under `flake.featureTestLib` (not `flake.lib`) because `flake.lib` is an
    # undeclared freeform output that flake-parts won't merge across modules.
    flake.featureTestLib.mkFeatureTest = {
      pkgs,
      feature,
      # Optional: a feature whose `provides` says everything needs no script.
      testScript ? "",
      requires ? (config.flake.featureMeta.${feature}.requires or []),
      provides ? (config.flake.featureMeta.${feature}.provides or {}),
      extraNixosModules ? [],
      # Extra home-manager modules merged into the test user's HM — used by feature
      # tests to stub secret-backed config (e.g. point SOPS at a fixture).
      extraHmModules ? [],
      launch ? null,
    }: let
      meta = config.flake.featureMeta or {};

      # Transitive closure of `requires` over featureMeta (feature itself excluded).
      closure = map (i: i.key) (builtins.genericClosure {
        startSet = map (m: {key = m;}) requires;
        operator = item: map (d: {key = d;}) ((meta.${item.key} or {}).requires or []);
      });

      enabled = [feature] ++ closure;
      nixosModules = map (m: config.flake.modules.nixos.${m} or {}) enabled;
      hmModules = map (m: config.flake.modules.homeManager.${m} or {}) enabled;

      # A feature with a home-manager part needs an account to attach to. The
      # feature test uses the neutral `tester` test identity, created by the SAME
      # mkHostUser factory the hosts use — so a hardcoded real login
      # inside a feature fails its feature test, and the wiring itself gets exercised.
      # Pure-system feature tests (no HM part in the closure) skip it for a leaner VM
      # — unless the feature declares `provides.userUnits`: a user unit runs in
      # some account's systemd instance, and `tester` is that account.
      hasHm = lib.any (m: (config.flake.modules.homeManager or {}) ? ${m}) enabled;
      declared = key: provides.${key} or [];
      needsTester = hasHm || declared "userUnits" != [] || launch != null || extraHmModules != [];
      # The module itself is always there, as on every host: system features may
      # add settings for all accounts (`desktop` does, for the cursor).
      hmWiring =
        [inputs.home-manager.nixosModules.home-manager]
        ++ lib.optionals needsTester [
          {
            home-manager = {
              backupFileExtension = "hm-bak";
              useGlobalPkgs = true;
              useUserPackages = true;
            };
          }
          (config.flake.lib.mkHostUser {
            login = "tester";
            userMeta = {
              fullName = "Test User";
              groups = [];
            };
            hmModules = hmModules ++ extraHmModules;
          })
        ];

      # ── generated assertions ─────────────────────────────────────────────────
      # The lines every feature test used to hand-copy, derived once from `kind` +
      # `provides`. Order: boot floor → HM activation → units/ports → binaries →
      # files, then the feature's own `testScript` for behaviour a declaration
      # can't express. `needsTester` above already knows whether a `tester`
      # account exists, so the HM wait is never guessed at.
      line = s: s + "\n";
      generated =
        line ''machine.wait_for_unit("multi-user.target")''
        + lib.optionalString needsTester (line ''machine.wait_for_unit("home-manager-tester.service")'')
        + lib.concatMapStrings (u: line ''machine.wait_for_unit("${u}")'') (declared "units")
        + lib.concatMapStrings (u: line ''machine.wait_for_unit("${u}", "tester")'') (declared "userUnits")
        + lib.concatMapStrings (n: line "machine.wait_for_open_port(${toString n})") (declared "ports")
        + lib.concatMapStrings (b: line ''machine.succeed("command -v ${b}")'') (declared "systemBins")
        + lib.concatMapStrings (b: line ''machine.succeed("su - tester -c 'command -v ${b}'")'') (declared "userBins")
        + lib.concatMapStrings (f: line ''machine.succeed("test -e ${f}")'') (declared "files")
        + lib.concatMapStrings (f: line ''machine.succeed("su - tester -c 'test -e ${f}'")'') (declared "userFiles");

      # ── launch level ─────────────────────────────────────────────────────────
      # niri needs a GPU, which the test VM does not have; sway draws in software
      # onto an output nobody sees, and answers which windows are open.
      launchScript = lib.optionalString (launch != null) ''
        import json
        import time

        def windows(node):
            found = [node] if node.get("pid") else []
            for child in node.get("nodes", []) + node.get("floating_nodes", []):
                found += windows(child)
            return found

        def app_ids():
            status, tree = machine.execute(
                "su - tester -c 'swaymsg -s $(ls /run/user/$(id -u)/sway-ipc.*.sock) -t get_tree'"
            )
            if status != 0:
                return []
            return [
                w.get("app_id") or w.get("window_properties", {}).get("class")
                for w in windows(json.loads(tree))
            ]

        machine.wait_for_unit("default.target", "tester")
        machine.succeed("systemctl --user --machine=tester@ start launch-test.service")
        for _ in range(120):
            if "${launch.window}" in app_ids():
                break
            time.sleep(1)
        # The process niri starts an app from exits right after the start. The app
        # has to survive that, which bwrap's --die-with-parent prevents.
        machine.succeed("kill -9 $(cat /run/user/$(id -u tester)/launch-parent.pid)")
        # An app that opens and dies at once does not count as started.
        time.sleep(5)
        open_windows = app_ids()
        if "${launch.window}" not in open_windows:
            print(machine.execute("journalctl _UID=$(id -u tester) --no-pager | grep -v dbus-broker | tail -60")[1])
            raise Exception(f"${launch.command} has no window '${launch.window}' (never opened, or died with its parent), only: {open_windows}")
      '';
      launchModule = {pkgs, ...}: let
        # Stays the app's parent until the test script kills it.
        launchParent = pkgs.writeShellScript "launch-parent" ''
          echo $$ > "$XDG_RUNTIME_DIR/launch-parent.pid"
          ${launch.command} &
          exec ${pkgs.coreutils}/bin/sleep infinity
        '';
      in {
        virtualisation.memorySize = lib.mkOverride 900 3072;
        virtualisation.cores = lib.mkOverride 900 2;
        environment.systemPackages = [pkgs.sway];
        users.users.tester.linger = true;
        systemd.user.services.launch-test = {
          environment = {
            WLR_BACKENDS = "headless";
            WLR_RENDERER = "pixman";
            WLR_LIBINPUT_NO_DEVICES = "1";
          };
          # The import is what every real session does; without it a program that
          # starts through `systemd-run --user` (t3code) finds no display.
          # A login shell: the app has to find itself on the account's PATH.
          serviceConfig.ExecStart = "${pkgs.bash}/bin/bash -lc 'exec sway --config ${pkgs.writeText "launch-test" "exec systemctl --user import-environment WAYLAND_DISPLAY DISPLAY && ${launchParent}\n"}'";
        };
      };

      # ── build level ──────────────────────────────────────────────────────────
      onlyLooks =
        launch
        == null
        && testScript == ""
        && lib.all (key: declared key == []) ["units" "userUnits" "ports"]
        && lib.all (f: lib.hasPrefix "/etc/" f || lib.hasPrefix "/run/current-system/" f) (declared "files");

      inherit (vmTest.nodes) machine;
      system = machine.system.build.toplevel;
      userBin = "${system}/etc/profiles/per-user/tester/bin";
      # `command -v` takes the first hit on PATH; so does this.
      wantBin = dirs: b: "want 'command ${b}' ${lib.concatMapStringsSep " " (d: "${d}/${b}") dirs}\n";
      buildCheck = pkgs.runCommand "feature-${feature}" {} (''
          missing=0
          want() {
            local what=$1 path
            shift
            for path; do
              if [ -e "$path" ]; then
                echo "found $what"
                return
              fi
            done
            echo "MISSING $what" >&2
            missing=1
          }
        ''
        + lib.concatMapStrings (wantBin ["${system}/sw/bin"]) (declared "systemBins")
        + lib.concatMapStrings (wantBin [userBin "${system}/sw/bin"]) (declared "userBins")
        + lib.concatMapStrings (f: "want ${f} ${system}${
          if lib.hasPrefix "/etc/" f
          then f
          else lib.removePrefix "/run/current-system" f
        }\n") (declared "files")
        + lib.concatMapStrings (f: "want '${f}' ${machine.home-manager.users.tester.home-files}/${lib.removePrefix "~/" f}\n") (declared "userFiles")
        # Built even when nothing is declared (runtimeUntestable): the system
        # has to come together.
        + ''
          test -e ${system}/init
          [ "$missing" = 0 ]
          echo ok > $out
        '');

      vmTest = pkgs.testers.runNixOSTest {
        name = "feature-${feature}";
        nodes.machine = {...}: {
          imports =
            [
              config.flake.modules.nixos.nixos # Core floor
              # Mirror the loader's injection: features' NixOS parts may ask
              # which accounts enable them (e.g. git). In the feature test that's
              # the test account with the whole closure. (A module-fn default like
              # `hostUsers ? {}` does NOT kick in — the module system always
              # queries _module.args for non-standard args.)
              (config.flake.onDemandLib.moduleArg [])
              {
                _module.args.hostUsers = lib.optionalAttrs hasHm {tester = enabled;};
                _module.args.enabledFeatures = enabled;
              }
            ]
            # A user's systemd instance only exists while the account has a
            # session, and nobody logs in to a headless VM. Lingering is the
            # stand-in for that login: it brings the instance up at boot, so
            # the `userUnits` waits have something to ask.
            ++ lib.optional (declared "userUnits" != []) {users.users.tester.linger = true;}
            ++ lib.optional (launch != null) launchModule
            ++ nixosModules
            ++ extraNixosModules
            ++ hmWiring;
        };
        testScript = generated + testScript + launchScript;
      };
    in
      if onlyLooks
      then buildCheck
      else vmTest;

    # `perSystemArgs.config` is the per-system config (its `checks` include the
    # ones other modules add); plain `config` stays the flake-level one.
    perSystem = {pkgs, ...} @ perSystemArgs: let
      meta = config.flake.featureMeta or {};
      tests = config.flake.featureTests or {};

      # The feature universe: every nixos OR home-manager module name, PLUS any
      # name with an explicit `featureMeta` (so a module-less feature that only
      # contributes global niriBinds — e.g. `personal-snippets` — still counts and
      # gets coverage-gated), minus the always-on bases (`nixos` = Core,
      # `homeManager`) and host pseudo-modules.
      isPseudo = n: n == "nixos" || n == "homeManager" || lib.hasPrefix "hosts/" n;
      featureNames =
        lib.filter (n: !(isPseudo n))
        (lib.unique (
          lib.attrNames (config.flake.modules.nixos or {})
          ++ lib.attrNames (config.flake.modules.homeManager or {})
          ++ lib.attrNames meta
        ));

      # Transitive `requires` closure of a feature over featureMeta (feature
      # excluded), mirroring mkFeatureTest's closure.
      reqClosure = f:
        map (i: i.key) (builtins.genericClosure {
          startSet = map (m: {key = m;}) ((meta.${f} or {}).requires or []);
          operator = item: map (d: {key = d;}) ((meta.${item.key} or {}).requires or []);
        });
      # The desktop stack itself (`desktop` + everything it requires, i.e. niri) is
      # exempt from the gui⇒desktop rule below — those features ARE the session.
      desktopStack = ["desktop"] ++ reqClosure "desktop";

      # ── feature-coverage (D) ─────────────────────────────────────────────────
      # Consistency (always on): a feature with `featureMeta` must have a feature
      # test and vice-versa, and meta/tests must name real features. This needs no
      # central list, so parallel rollout doesn't fight over a shared file — each
      # feature is self-consistent on its own. Completeness (every feature has
      # meta+test) is gated by `enforceAll`; flip it to true once the rollout (G)
      # is done.
      metaNames = lib.attrNames meta;
      testNames = lib.attrNames tests;
      # Rollout (G) complete — every feature must now have featureMeta + a feature test.
      enforceAll = true;

      # ── kind ⇒ provides (rigor level, enforced) ─────────────────────
      # `kind` says what a feature *is*; `provides` says what it puts on the
      # system. This pairing is what stops a test from existing while asserting
      # nothing. `runtimeUntestable` features are exempt — by definition their
      # runtime can't be reached from a VM. (Unknown `provides` keys need no
      # check here anymore — the featureMeta option type rejects them at eval.)
      provOf = f: (meta.${f} or {}).provides or {};
      declares = f: keys: lib.any (k: (provOf f).${k} or [] != []) keys;
      testable = f: !((meta.${f} or {}).runtimeUntestable or false);
      kindOf = f: (meta.${f} or {}).kind or null;

      # A `su - tester` assertion needs the tester account, which mkFeatureTest
      # only creates when the closure carries a home-manager part.
      closureHasHm = f:
        lib.any (m: (config.flake.modules.homeManager or {}) ? ${m})
        ([f] ++ reqClosure f);

      rigorProblems =
        # cli/gui must put a binary somewhere
        map (f: "  ${kindOf f} feature '${f}' declares no binary — add featureMeta.${f}.provides.systemBins or .userBins (or mark it runtimeUntestable)")
        (lib.filter (f: testable f && !(declares f ["systemBins" "userBins"]))
          (lib.filter (f: builtins.elem (kindOf f) ["cli" "gui"]) metaNames))
        # service must name a unit — a system one or one in the user's instance
        ++ map (f: "  service feature '${f}' declares no unit — add featureMeta.${f}.provides.units or .userUnits (or mark it runtimeUntestable)")
        (lib.filter (f: testable f && !(declares f ["units" "userUnits"]))
          (lib.filter (f: kindOf f == "service") metaNames))
        # a tester-scoped assertion with no tester account could never run
        ++ map (f: "  feature '${f}' declares provides.userBins/userFiles but neither it nor its `requires` closure has a home-manager part — there is no `tester` account to assert against")
        (lib.filter (f: declares f ["userBins" "userFiles"] && !(closureHasHm f)) metaNames)
        # a stub can only stand in for a program somebody starts
        ++ map (f: "  feature '${f}' declares featureMeta.${f}.onDemand but also units or ports — a service cannot be downloaded on first start")
        (lib.filter (f: meta.${f}.onDemand != null && declares f ["units" "userUnits" "ports"]) metaNames)
        ++ map (f: "  feature '${f}' declares featureMeta.${f}.onDemand but no systemBins/userBins for the stub to replace")
        (lib.filter (f: meta.${f}.onDemand != null && !(declares f ["systemBins" "userBins"])) metaNames);

      # A misspelled owner would silently drop the key or the window rule.
      niriOwners =
        lib.unique (map (name: lib.head (lib.splitString "/" name))
          (lib.concatMap lib.attrNames [config.flake.niriBinds config.flake.niriWindowRules config.flake.menuEntries config.flake.agentFacts]));

      problems =
        map (f: "  feature '${f}' has featureMeta but no feature test (featureTests entry)") (lib.subtractLists testNames metaNames)
        ++ map (f: "  feature '${f}' has a feature test but no featureMeta") (lib.subtractLists metaNames testNames)
        ++ map (n: "  featureMeta.'${n}' does not name a real feature") (lib.filter (n: !(builtins.elem n featureNames)) metaNames)
        ++ map (n: "  featureTests.'${n}' does not name a real feature") (lib.filter (n: !(builtins.elem n featureNames)) testNames)
        ++ lib.concatMap (
          n:
            map (c: "  featureMeta.'${n}'.conflicts names '${c}', which is not a real feature")
            (lib.filter (c: !(builtins.elem c featureNames)) (meta.${n}.conflicts or []))
        )
        metaNames
        ++ lib.optionals enforceAll (map (f: "  feature '${f}' has no featureMeta/feature test — every feature must have one") (lib.subtractLists metaNames featureNames))
        # gui⇒desktop (CONTEXT.md): a `kind = "gui"` feature must reach
        # `desktop` through its `requires`, so its feature test boots the real
        # graphical session instead of silently passing on `core` alone. The
        # desktop stack itself (niri) is exempt.
        ++ map (f: "  gui feature '${f}' must `requires` \"desktop\" (directly or transitively) — see CONTEXT.md")
        (lib.filter
          (f: !(builtins.elem f desktopStack) && !(builtins.elem "desktop" (reqClosure f)))
          (lib.filter (f: (meta.${f}.kind or null) == "gui") metaNames))
        ++ map (n: "  a niri bind, window rule, menu entry or agent fact is named after '${n}', which is not a real feature")
        (lib.filter (n: !(builtins.elem n featureNames)) niriOwners)
        ++ rigorProblems;

      # Generate one check per registered feature test: checks.feature-<name>.
      featureChecks =
        lib.mapAttrs' (
          name: spec:
            lib.nameValuePair "feature-${name}"
            (config.flake.featureTestLib.mkFeatureTest (spec
              // {
                inherit pkgs;
                feature = name;
              }))
        )
        tests;

      # Features some host actually enables (system + every account's list).
      # `requires` needs no closure here: loadHost already hard-fails unless
      # every dependency is enabled on the same host.
      enabledFeatures = lib.unique (lib.concatMap (
        spec: spec.system ++ lib.concatLists (lib.attrValues spec.users)
      ) (lib.attrValues config.flake.hostSpecs));
      unusedTestChecks = map (f: "feature-${f}") (lib.subtractLists enabledFeatures testNames);
    in {
      # What CI builds: every check minus the feature tests of features no host
      # enables. `nix flake check` and `checks.<system>.feature-<name>` still
      # cover everything; enabling a feature on a host puts it back in CI.
      legacyPackages.ciChecks =
        lib.filterAttrs (name: _: !(builtins.elem name unusedTestChecks)) perSystemArgs.config.checks;

      checks =
        featureChecks
        // {
          feature-coverage =
            lib.throwIf (problems != []) ''
              feature-coverage failed:
              ${lib.concatStringsSep "\n" problems}
            ''
            (pkgs.runCommand "feature-coverage-ok" {} "echo 'coverage ok' > $out");

          # Harness self-test: proves the Core floor boots and that mkFeatureTest +
          # flake.checks plumbing works, independent of any real feature.
          core-smoke = config.flake.featureTestLib.mkFeatureTest {
            inherit pkgs;
            feature = "core-smoke"; # not a real module → resolves to {}
            requires = [];
            testScript = ''
              machine.succeed("command -v tree")
              machine.fail("systemctl cat display-manager.service")
              # No sound, no terminal emulator: a server carries this floor too.
              machine.fail("systemctl --global cat pipewire.service")
              machine.fail("command -v ghostty")
              # ...but an SSH session from Ghostty has to work.
              machine.succeed("TERM=xterm-ghostty tput clear")
            '';
          };

          # Mechanism feature test: the per-user wiring itself. Two test
          # accounts built by the same mkHostUser factory the hosts use; asserts
          # what used to live in the dissolved `work-user` feature — isolation is
          # a property of the loader, not of any feature: HM parts attach only to
          # the listing account, shell/privileges come only from the identity
          # (meta.users), homes are mutually unreadable (default homeMode 700).
          host-users = pkgs.testers.runNixOSTest {
            name = "host-users-mechanism";
            nodes.machine = {...}: {
              imports = [
                config.flake.modules.nixos.nixos # Core floor
                config.flake.modules.nixos.fish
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
                  userMeta = {
                    fullName = "Test User";
                    groups = ["wheel"];
                    shell = "fish";
                  };
                  hmModules = [
                    config.flake.modules.homeManager.fish
                    config.flake.modules.homeManager.wallpapers
                  ];
                })
                (config.flake.lib.mkHostUser {
                  login = "tester2";
                  userMeta = {
                    fullName = "Second Test User";
                    # Two accounts of one person share a fullName; displayName is
                    # what the greeter shows, so it must win over fullName here
                    # while git (fullName) keeps the plain name.
                    displayName = "Second Test User (Work)";
                    groups = [];
                  };
                  hmModules = [];
                })
              ];
            };
            testScript = ''
              machine.wait_for_unit("multi-user.target")
              machine.wait_for_unit("home-manager-tester.service")
              machine.wait_for_unit("home-manager-tester2.service")

              # Accounts exist, identity (GECOS) comes from userMeta.
              machine.succeed("getent passwd tester | grep -q 'Test User'")
              machine.succeed("getent passwd tester2 | grep -q 'Second Test User'")

              # The greeter label (GECOS) is displayName when set, fullName
              # otherwise — so two accounts of one person stay distinguishable.
              machine.succeed("getent passwd tester | cut -d: -f5 | grep -qx 'Test User'")
              machine.succeed("getent passwd tester2 | cut -d: -f5 | grep -qx 'Second Test User (Work)'")

              # Login shell comes from userMeta.shell, not from the fish feature.
              machine.succeed("getent passwd tester | cut -d: -f7 | grep -q fish")
              machine.fail("getent passwd tester2 | cut -d: -f7 | grep -q fish")

              # HM parts attach ONLY to the account that lists the feature.
              machine.succeed("test -f /home/tester/Pictures/Wallpapers/wallhaven_p92g1m.jpg")
              machine.fail("test -e /home/tester2/Pictures")
              machine.succeed("su - tester -c 'command -v direnv'")
              machine.fail("su - tester2 -c 'command -v direnv'")

              # Privilege comes only from the identity's groups.
              machine.succeed("id -nG tester | grep -qw wheel")
              machine.fail("id -nG tester2 | grep -qw wheel")
              machine.fail("su - tester2 -c 'sudo -n true'")

              # Homes mutually unreadable (NixOS default homeMode 700).
              machine.fail("su - tester2 -c 'ls /home/tester'")
              machine.fail("su - tester -c 'ls /home/tester2'")
            '';
          };
        };
    };
  };
}
