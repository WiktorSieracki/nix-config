{
  config,
  lib,
  ...
}: let
  inherit (config.flake) featureMeta programNames;

  scripts = pkgs:
    pkgs.runCommand "usage-history-scripts" {} ''
      mkdir $out
      cp ${./collect.py} $out/collect.py
      cp ${./report.py} $out/report.py
      cp ${./main.py} $out/main.py
      cp ${programNames} $out/program_names.py
    '';

  # Which feature put a package there: a definition made in this repo names its
  # module. `null` for the rest, what NixOS modules and home-manager bring.
  featureOf = file: let
    found = builtins.match ".*, via option flake\\.modules\\.(nixos|homeManager)\\.(.*)" file;
  in
    if found == null
    then null
    else lib.elemAt found 1;
  originsOf = option:
    lib.concatMap (definition: let
      feature = featureOf definition.file;
    in
      # Without context: the names must not pull the packages in.
      lib.optionals (feature != null) (lib.concatMap (package:
          map (output: lib.nameValuePair (builtins.unsafeDiscardStringContext package.${output}.outPath) feature)
          (package.outputs or ["out"]))
        (lib.filter lib.isDerivation definition.value)))
    option.definitionsWithLocations;

  # Command → feature, for packages a NixOS or home-manager module installs.
  commandsOf = enabled:
    lib.listToAttrs (lib.concatMap (f:
        map (name: lib.nameValuePair name f) (with featureMeta.${f}.provides; systemBins ++ userBins))
      (lib.filter (f: featureMeta ? ${f}) enabled));

  runtime = "/run/usage-history";
in {
  # What programs and services used, and when a program was last used. Names,
  # times and amounts only, on this machine only, for 180 days: notes.md.
  flake.modules.nixos.usage-history = {
    config,
    options,
    pkgs,
    enabledFeatures,
    ...
  }: let
    python = lib.getExe pkgs.python3;
    accton = "${pkgs.acct}/bin/accton";
  in {
    home-manager.sharedModules = [
      ({options, ...}: {
        options.usageHistory.origins = lib.mkOption {
          type = lib.types.raw;
          internal = true;
          readOnly = true;
          default = originsOf options.home.packages;
          defaultText = "the packages of this account and the features they come from";
        };
      })
    ];

    environment = {
      systemPackages = [
        (pkgs.writeShellScriptBin "usage-history" ''exec ${python} -I ${scripts pkgs}/main.py "$@"'')
      ];
      etc."usage-history/packages.json".text = builtins.toJSON {
        # A package can come from several features; removing one is not enough.
        packages = lib.mapAttrs (_: origins: lib.unique (map (origin: origin.value) origins)) (lib.groupBy (origin: origin.name) (
          originsOf options.environment.systemPackages
          ++ lib.concatMap (user: user.usageHistory.origins) (lib.attrValues config.home-manager.users)
        ));
        commands = commandsOf enabledFeatures;
      };
    };

    systemd = {
      # The kernel stops writing when 2 % of the file system are left, so a
      # collector that fails for days cannot fill the memory.
      mounts = [
        {
          what = "tmpfs";
          where = runtime;
          type = "tmpfs";
          options = "size=16M,mode=0700,nosuid,nodev,noexec";
        }
      ];
      services = {
        # Not in the collector: the kernel stops accounting when the mount
        # namespace of the process that turned it on goes away.
        usage-history-accounting = {
          description = "Kernel process accounting for usage-history";
          wantedBy = ["multi-user.target"];
          unitConfig.RequiresMountsFor = runtime;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            UMask = "0077";
            ExecStartPre = "${pkgs.coreutils}/bin/touch ${runtime}/accounting";
            ExecStart = "${accton} ${runtime}/accounting";
            ExecStop = "${accton} off";
          };
        };
        usage-history = {
          description = "Add one sample to the usage history";
          requires = ["usage-history-accounting.service"];
          after = ["usage-history-accounting.service"];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${python} -I ${scripts pkgs}/main.py --collect /var/lib/usage-history ${runtime}";
            Group = "wheel";
            StateDirectory = "usage-history";
            StateDirectoryMode = "0750";
            UMask = "0027";
            Nice = 19;
            IOSchedulingClass = "idle";
            MemoryMax = "256M";
            TimeoutStartSec = 60;
            # To see which executable a process of another account runs.
            CapabilityBoundingSet = ["CAP_SYS_PTRACE"];
            NoNewPrivileges = true;
            PrivateNetwork = true;
            RestrictAddressFamilies = "none";
            IPAddressDeny = "any";
            ProtectSystem = "strict";
            ProtectHome = true;
            ReadWritePaths = [runtime];
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectKernelModules = true;
            ProtectKernelTunables = true;
            RestrictNamespaces = true;
            LockPersonality = true;
          };
        };
      };
      timers.usage-history = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "5min";
          AccuracySec = "30s";
        };
      };
    };
  };

  flake.agentFacts.usage-history = _: [
    "`usage-history --json` (read-only) tells what has run strangely long, used too much, failed or not been used lately. The data is private: never put it into an issue, a commit or a pull request."
  ];

  flake.menuEntries.usage-history = _: [
    {
      group = "System";
      label = "What uses too much, fails or is not used";
      command = "usage-history";
      terminal = true;
    }
  ];

  flake.featureMeta.usage-history = {
    requires = ["doctor"];
    kind = "service";
    provides = {
      units = ["usage-history-accounting.service" "usage-history.timer"];
      systemBins = ["usage-history"];
      files = ["/etc/usage-history/packages.json"];
    };
  };

  flake.featureTests.usage-history = {
    # A home-manager part, so that the VM has the `tester` account.
    extraHmModules = [{}];
    extraNixosModules = [
      ({pkgs, ...}: {
        environment.systemPackages = [pkgs.python3];
        users.users = {
          tester.extraGroups = ["wheel"];
          stranger.isNormalUser = true;
        };
        # The test takes its samples itself.
        systemd.timers.usage-history.timerConfig.OnBootSec = lib.mkForce "1h";
        systemd.services.broken.serviceConfig.ExecStart = "/run/current-system/sw/bin/false";
      })
    ];
    testScript = builtins.readFile ./test_vm.py;
  };

  perSystem = {pkgs, ...}: {
    checks.usage-history-unit = pkgs.runCommand "usage-history-unit" {nativeBuildInputs = [pkgs.python3];} ''
      cp ${scripts pkgs}/*.py .
      cp ${./test_usage_history.py} test_usage_history.py
      HOME=$PWD TZ=UTC python3 -m unittest -v test_usage_history 2>&1 | tee $out
    '';
  };
}
