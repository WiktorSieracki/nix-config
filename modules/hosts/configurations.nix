{
  lib,
  config,
  inputs,
  withSystem,
  ...
}: let
  mkNixos = system: cls: name:
    lib.nixosSystem {
      inherit system;
      modules = [
        config.flake.modules.nixos.${cls}
        config.flake.modules.nixos."hosts/${name}"
        {
          networking.hostName = lib.mkDefault name;
          nixpkgs.hostPlatform = lib.mkDefault system;
          # The flake's own instance (parts.nix) instead of a second one for the
          # host: `self.packages.*` (niri, noctalia, ...) already uses it. NixOS
          # fails if anything still sets nixpkgs.config; an overlay works, but
          # brings the second instance back.
          nixpkgs.pkgs = withSystem system ({pkgs, ...}: pkgs);
          nixpkgs.config = {};
          # The commit a generation was built from, shown by `nixos-version
          # --configuration-revision` and `nixos-rebuild list-generations`, so
          # "which commit was the last good one" has an answer. A build from a
          # dirty tree records the `-dirty` rev.
          system.configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;
          # This value determines the NixOS release from which the default
          # settings for stateful data, like file locations and database versions
          # on your system were taken. It‘s perfectly fine and recommended to leave
          # this value at the release version of the first install of this system.
          # Before changing this value read the documentation for this option
          # (e.g. man configuration.nix or on https://search.nixos.org/options?&show=system.stateVersion&from=0&size=50&sort=relevance&type=packages&query=stateVersion).
          system.stateVersion = "24.11";
        }
      ];
    };

  linux = mkNixos "x86_64-linux" "nixos";

  # The flake-level config, for functions whose module argument shadows it.
  config' = config;
in {
  # `flake.lib` is an undeclared freeform flake output, so flake-parts can't
  # merge contributions from more than one module. Keep ALL of `flake.lib` here
  # (sole writer); other harness helpers live under their own attr (e.g.
  # feature-tests.nix → `flake.featureTestLib.mkFeatureTest`) and are only *read* elsewhere.
  flake.lib.mkSystems = {
    inherit linux;
  };

  # mkHostUser — the single account factory. Creates the Unix user
  # from its `flake.meta.users` entry and wires its home-manager evaluation:
  # the per-user HM modules plus a foundation that injects `userMeta`
  # (identity + `login`) via `_module.args`, so user features never hardcode a
  # login. Shared by loadHost (real hosts) and mkFeatureTest (the neutral `tester`
  # test account), so the feature tests exercise the same wiring the hosts use.
  flake.lib.mkHostUser = {
    login,
    userMeta,
    hmModules ? [],
    # A passwordSecret can only be honored where the sops module exists; on
    # secret-less hosts (vm/iso) the account is created without it and the
    # host sets its own initialPassword. loadHost derives this from the spec.
    sopsAvailable ? true,
    # Features whose package is replaced by a download-on-first-start stub.
    onDemand ? [],
  }: let
    hasSopsPassword = (userMeta ? passwordSecret) && sopsAvailable;
  in
    {
      pkgs,
      config,
      ...
    }:
      {
        users.users.${login} =
          {
            isNormalUser = true;
            # GECOS is what the SDDM greeter labels the account with, so it takes
            # displayName when the identity distinguishes the two (fullName alone
            # made the two accounts of one person indistinguishable at login).
            description = userMeta.displayName or userMeta.fullName or login;
            extraGroups = userMeta.groups or [];
          }
          // lib.optionalAttrs (userMeta ? shell) {
            shell = pkgs.${userMeta.shell};
          }
          // lib.optionalAttrs (userMeta ? authorizedKeys) {
            openssh.authorizedKeys.keys = userMeta.authorizedKeys;
          }
          // lib.optionalAttrs hasSopsPassword {
            hashedPasswordFile = config.sops.secrets.${userMeta.passwordSecret}.path;
          };

        home-manager.users.${login}.imports =
          hmModules
          ++ lib.optional (onDemand != []) config'.flake.onDemandLib.tidyUp
          ++ [
            (config'.flake.onDemandLib.moduleArg onDemand)
            {
              _module.args.userMeta = userMeta // {inherit login;};
              home.username = login;
              home.homeDirectory = "/home/${login}";
              home.stateVersion = "24.11";
              programs.home-manager.enable = true;
            }
          ];
      }
      # The password hash must be decrypted before user creation (sysusers runs
      # early), hence neededForUsers. Guarded so hosts/feature tests without the sops
      # module never even mention the option.
      // lib.optionalAttrs hasSopsPassword {
        sops.secrets.${userMeta.passwordSecret}.neededForUsers = true;
      };

  # expandSpec — a features.json spec with every "@<bundle>" replaced by the
  # features it stands for (hosts/bundles.nix).
  flake.lib.expandSpec = spec: let
    inherit (config.flake) bundles;
    expand = part: names:
      lib.unique (lib.concatMap (
          name:
            if !(lib.hasPrefix "@" name)
            then [name]
            else
              (bundles.${
                  lib.removePrefix "@" name
                } or (throw
                  "features.json names the bundle '${name}', which does not exist. Known: ${
                    lib.concatMapStringsSep ", " (b: "@" + b) (lib.attrNames bundles)
                  }"))
              .${
                part
              }
        )
        names);
  in {
    system = expand "system" (spec.system or []);
    users = lib.mapAttrs (_: expand "user") (spec.users or {});
    onDemand = expand "onDemand" (spec.onDemand or []);
  };

  # loadHost — assembles a host from its features.json spec:
  #   { system = [ ... ];               # machine features (hardware, services)
  #     users.<login> = [ ... ];        # per-account user features
  #     onDemand = [ ... ]; }           # of those: download on first start
  # NixOS parts of every mentioned feature merge globally (that's how NixOS
  # works); home-manager parts attach ONLY to the accounts that list them.
  # "@<bundle>" in a list stands for several features (expandSpec).
  # Accounts themselves are created from the `users` keys via mkHostUser, with
  # identity from flake.meta.users. Validation hard-fails (no auto-pulling): a
  # feature's `requires` must be satisfied by `system` plus the same user's own
  # list; a feature with a home-manager part may not sit in
  # `system` (its HM half would silently attach to nobody).
  flake.lib.loadHost = config: rawSpec:
    assert builtins.isAttrs rawSpec;
    let
      spec = config.flake.lib.expandSpec rawSpec;
      meta = config.flake.featureMeta or {};
      usersMeta = config.flake.meta.users or {};
      inherit (spec) system users onDemand;
      logins = builtins.attrNames users;

      reqs = m: (meta.${m} or {}).requires or [];
      missing = enabled: m: lib.filter (d: !(builtins.elem d (system ++ enabled))) (reqs m);

      # Mutually exclusive features (e.g. two skill sets that both ship a `tdd`
      # skill, so both would define the same home.file). Scoped like `requires`:
      # what matters is what one account sees, `system` plus its own list.
      # Without this the clash surfaces as an opaque home-manager "conflicting
      # definition values" error naming a file; this names both features.
      conflicts = m: (meta.${m} or {}).conflicts or [];
      # Declaring the conflict on either side is enough — the pair is rendered
      # name-sorted so a mutual declaration doesn't report it twice.
      clashes = enabled:
        lib.unique (lib.concatMap (
            m:
              map (c: lib.concatStringsSep " and " (lib.sort (a: b: a < b) ["'${m}'" "'${c}'"]))
              (lib.filter (c: c != m && builtins.elem c enabled) (conflicts m))
          )
          enabled);
      systemClashes = clashes system;

      # A features.json name is real iff it has a NixOS part, a home-manager
      # part, or an explicit featureMeta (the last covers module-less features
      # like `personal-snippets` that only add global niriBinds). Without this,
      # `... or {}` below silently turns a typo or stale name into a no-op,
      # undermining "features.json is the source of truth".
      isFeature = m:
        (config.flake.modules.nixos ? ${m})
        || (config.flake.modules.homeManager ? ${m})
        || (meta ? ${m});

      errs =
        map (m: "  system feature '${m}' is not a known feature (no NixOS/home-manager module and no featureMeta)")
        (lib.filter (m: !(isFeature m)) system)
        ++ lib.concatMap (
          u:
            map (m: "  feature '${m}' (user '${u}') is not a known feature (no NixOS/home-manager module and no featureMeta)")
            (lib.filter (m: !(isFeature m)) users.${u})
        )
        logins
        ++ lib.concatMap (
          m:
            map (d: "  system feature '${m}' requires '${d}' but `system` does not enable it")
            (missing [] m)
        )
        system
        ++ lib.concatMap (
          u:
            lib.concatMap (
              m:
                map (d: "  feature '${m}' (user '${u}') requires '${d}' but neither `system` nor `users.${u}` enables it")
                (missing users.${u} m)
            )
            users.${u}
        )
        logins
        ++ map (p: "  features ${p} conflict — `system` may enable only one")
        systemClashes
        ++ lib.concatMap (
          u:
            map (p: "  features ${p} conflict — user '${u}' may enable only one")
            (lib.subtractLists systemClashes (clashes (system ++ users.${u})))
        )
        logins
        ++ lib.optional (builtins.elem "desktop" allFeatures && !(lib.any (m: (meta.${m} or {}).session or false) allFeatures))
        "  'desktop' needs at least one session — also enable one of: ${lib.concatStringsSep ", " (lib.attrNames (lib.filterAttrs (_: m: m.session) meta))}"
        ++ map (u: "  host declares user '${u}' but flake.meta.users has no entry for it")
        (lib.filter (u: !(usersMeta ? ${u})) logins)
        ++ map (m: "  feature '${m}' has a home-manager part but is enabled in `system` — move it to a user list, or its HM half attaches to nobody")
        (lib.filter (m: config.flake.modules.homeManager ? ${m}) system)
        ++ map (m: "  feature '${m}' is listed in `onDemand` but no list of this host enables it")
        (lib.subtractLists allFeatures onDemand)
        ++ map (m: "  feature '${m}' cannot be on demand: it has no featureMeta.${m}.onDemand (services never can — they have to be there before anyone opens them)")
        (lib.filter (m: isFeature m && (meta.${m}.onDemand or null) == null) onDemand);

      # Sorted, so that the order of names in features.json (or whether they come
      # from a bundle) never changes the system.
      canonical = names: lib.sort (a: b: a < b) (lib.unique names);
      allFeatures = canonical (system ++ lib.concatLists (lib.attrValues users));

      userModules =
        map (
          login:
            config.flake.lib.mkHostUser {
              inherit login;
              userMeta = usersMeta.${login};
              sopsAvailable = builtins.elem "sops" system;
              inherit onDemand;
              hmModules =
                # The always-on HM floor (NH_FLAKE) plus the
                # user's own features.
                [config.flake.modules.homeManager.homeManager]
                ++ map (m: config.flake.modules.homeManager.${m} or {}) (canonical users.${login});
            }
        )
        logins;
    in
      lib.throwIf (errs != []) ''
        host spec validation failed — fix features.json / flake.meta.users:
        ${lib.concatStringsSep "\n" errs}
      ''
      ((map (m: config.flake.modules.nixos.${m} or {}) allFeatures)
        ++ [
          (config.flake.onDemandLib.moduleArg onDemand)
          {
            imports = [inputs.home-manager.nixosModules.home-manager];

            home-manager = {
              # No leading dot: home-manager inserts its own, so ".bak" would
              # produce "settings.json..bak". `overwriteBackup` keeps a stale
              # backup from failing the next activation on a file collision.
              backupFileExtension = "hm-bak";
              overwriteBackup = true;
              useGlobalPkgs = true;
              useUserPackages = true;
            };

            # Lets a feature's NixOS part know which accounts enable it (e.g.
            # git renders one sops email template per user that lists it).
            _module.args.hostUsers = users;
            # Every feature of this host, whoever enables it (niri's config).
            _module.args.enabledFeatures = allFeatures;
          }
        ]
        ++ userModules);
}
