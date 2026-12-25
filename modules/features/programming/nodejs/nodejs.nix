{
  flake.modules.nixos.nodejs = {pkgs, ...}: {
    environment.systemPackages = with pkgs; [
      nodejs
      pnpm
    ];

    # Weekly `pnpm store prune`: only store files no registered project links.
    # npm has no timer on purpose, see notes.md.
    systemd.user.services.pnpm-store-prune = {
      description = "Remove unused packages from the pnpm store";
      unitConfig = {
        ConditionUser = "!@system";
        ConditionPathIsDirectory = "%h/.local/share/pnpm/store";
      };
      # Prune deletes `pnpm dlx` installs by age, used or not. The default is one
      # day, which would pull the files from under a running `dlx` server.
      environment.PNPM_CONFIG_DLX_CACHE_MAX_AGE = toString (30 * 24 * 60);
      serviceConfig = {
        Type = "oneshot";
        WorkingDirectory = "%h";
        ExecStart = "${pkgs.pnpm}/bin/pnpm store prune";
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };
    systemd.user.timers.pnpm-store-prune = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnCalendar = "weekly";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };
  };

  # Pure system feature: Node.js and pnpm on PATH.
  flake.featureMeta.nodejs = {
    requires = [];
    kind = "cli";
    provides.systemBins = ["node" "pnpm"];
    provides.userUnits = ["pnpm-store-prune.timer"];
  };

  # feature test: `provides` covers PATH; the version calls are the runtime smoke.
  flake.featureTests.nodejs = {
    testScript = ''
      machine.succeed("node --version")
      machine.succeed("pnpm --version")

      def tester(command):
          return machine.succeed(f"su - tester -c '{command}'")

      check = "bash ${./prune-check.sh}"
      tester(f"{check} setup")
      tester("XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user start pnpm-store-prune.service")
      tester(f"{check} pruned")
    '';
  };
}
