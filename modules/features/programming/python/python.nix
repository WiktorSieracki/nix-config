{
  flake.modules.nixos.python = {pkgs, ...}: {
    environment.systemPackages = with pkgs; [
      python314
      uv
      ruff
    ];

    # Weekly `uv cache prune`: only entries nothing in the current uv refers to.
    systemd.user.services.uv-cache-prune = {
      description = "Remove unused entries from the uv cache";
      unitConfig.ConditionUser = "!@system";
      path = [pkgs.uv pkgs.util-linux];
      script = ''
        lock="$(uv cache dir)/.lock"
        [ -e "$lock" ] || exit 0
        # Each uv process holds a shared lock, as long as its child runs.
        flock --nonblock --exclusive "$lock" true || {
          echo "uv is running, trying again next week"
          exit 0
        }
        uv cache prune
      '';
      serviceConfig = {
        Type = "oneshot";
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };
    systemd.user.timers.uv-cache-prune = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnCalendar = "weekly";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };
  };

  # Pure system feature: Python 3.14, uv, and ruff on PATH.
  flake.featureMeta.python = {
    requires = [];
    kind = "cli";
    provides.systemBins = ["python3" "uv" "ruff"];
    provides.userUnits = ["uv-cache-prune.timer"];
  };

  # feature test: `provides` covers PATH; the version calls are the runtime smoke.
  flake.featureTests.python = {
    testScript = ''
      machine.succeed("python3 --version")
      machine.succeed("uv --version")
      machine.succeed("ruff --version")

      def tester(command):
          return machine.succeed(f"su - tester -c '{command}'")

      def prune():
          tester("XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user start uv-cache-prune.service")

      check = "bash ${./prune-check.sh}"
      tester(f"{check} setup")
      # A running uv holds the cache lock: the unit skips instead of failing.
      tester(f"{check} hold >/dev/null 2>&1 &")
      machine.wait_until_succeeds("test -e /home/tester/prune-check/holding")
      prune()
      tester(f"{check} busy")
      machine.succeed("pkill -u tester -f time.sleep")
      machine.wait_until_fails("pgrep -u tester -x uv")
      prune()
      tester(f"{check} pruned")
    '';
  };
}
