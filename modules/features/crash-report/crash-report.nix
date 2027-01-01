{
  config,
  lib,
  ...
}: let
  inherit (config.flake) agentSkillsLib featureMeta programNames;
  inherit (config.flake.meta.programs) terminal;

  # Command → feature that brings it, and every feature under its own name.
  featuresByName = enabled: let
    bins = f: with featureMeta.${f}.provides; systemBins ++ userBins;
  in
    lib.listToAttrs (lib.concatMap (f: map (name: lib.nameValuePair name f) ([f] ++ bins f))
      (lib.filter (f: featureMeta ? ${f}) enabled));

  # Copies, not links: Python looks for modules next to the resolved script.
  scripts = pkgs:
    pkgs.runCommand "crash-report" {} ''
      mkdir $out
      cp ${./crash_report.py} $out/crash_report.py
      cp ${programNames} $out/program_names.py
    '';
in {
  # A crashed program raises a notification with a button that hands the crash
  # to an agent. Idea: omarchy-crash-watch.
  flake.modules.nixos.crash-report = {enabledFeatures, ...}: {
    environment.etc."crash-report/features.json".text = builtins.toJSON (featuresByName enabledFeatures);
  };

  flake.modules.homeManager.crash-report = {
    pkgs,
    lib,
    ...
  }: {
    systemd.user.services.crash-report = {
      Unit.Description = "Offer to find out why a program crashed";
      Install.WantedBy = ["default.target"];
      Service = {
        ExecStart = "${lib.getExe pkgs.python3Minimal} ${scripts pkgs}/crash_report.py";
        Environment = [
          # The buttons start the user's own programs (t3, main-agent), so this
          # is the PATH of a login.
          "PATH=${lib.makeBinPath [pkgs.libnotify]}:/run/wrappers/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin"
          "CRASH_REPORT_TERMINAL=${lib.getExe pkgs.${terminal}}"
        ];
        Restart = "on-failure";
        # An account without a journal yet makes journalctl give up at once.
        RestartSec = 30;
      };
    };

    home.file = agentSkillsLib.links {crash-report = ./skill;};
  };

  flake.featureMeta.crash-report = {
    requires = ["desktop" "main-agent"];
    kind = "service";
    provides = {
      userUnits = ["crash-report.service"];
      userFiles = ["~/.claude/skills/crash-report/SKILL.md"];
    };
  };

  # feature test: a real crash becomes one notification, and only the button
  # hands it to the agent. notify-send is replaced: there is no screen here.
  # Names, the quiet minute and muting are covered by the unit tests below.
  flake.featureTests.crash-report = {
    extraHmModules = [
      ({
        pkgs,
        lib,
        ...
      }: {
        # systemd takes the last PATH it reads.
        systemd.user.services.crash-report.Service.Environment = lib.mkAfter [
          "PATH=${lib.makeBinPath [
            (pkgs.writeShellScriptBin "notify-send" ''
              echo "$@" >> /tmp/notifications
              cat /tmp/answer
            '')
            (pkgs.writeShellScriptBin "t3" ''
              echo "$@" >> /tmp/t3-calls
              [ "$2" = app ] || cat >> /tmp/t3-message
            '')
          ]}:/run/current-system/sw/bin"
        ];
      })
    ];
    testScript = ''
      def crash(program):
          machine.succeed(f"su - tester -c '{program} 1000 & sleep 0.3; kill -SEGV $!'")

      machine.succeed("su - tester -c 'mkdir -p ~/.config/nix-config; touch /tmp/answer'")
      crash("sleep")
      machine.wait_until_succeeds("grep -q 'sleep crashed SIGSEGV' /tmp/notifications", timeout=30)
      for _ in range(4):
          crash("sleep")
      machine.succeed("sleep 5")
      shown = machine.succeed("grep 'sleep crashed' /tmp/notifications").splitlines()
      assert len(shown) == 1, shown
      machine.fail("test -e /tmp/t3-calls")

      machine.succeed("su - tester -c 'echo why > /tmp/answer'")
      crash("tail -f /dev/null --sleep-interval")
      machine.wait_until_succeeds("grep -q 'thread start' /tmp/t3-calls", timeout=30)
      machine.wait_until_succeeds("grep -q 'Signal: SIGSEGV' /tmp/t3-message", timeout=30)
    '';
  };

  perSystem = {pkgs, ...}: {
    checks.crash-report-unit = pkgs.runCommand "crash-report-unit" {nativeBuildInputs = [pkgs.python3];} ''
      cp ${scripts pkgs}/*.py .
      cp ${./test_crash_report.py} test_crash_report.py
      HOME=$PWD python3 -m unittest -v test_crash_report 2>&1 | tee $out
    '';
  };
}
