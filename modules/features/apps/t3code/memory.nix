{config, ...}: {
  # Who gives up memory first when agents fill it: the agents, then everything
  # else, and last the T3 Code server and the graphical session. The values are
  # those of `t3 service protect` and of the unit T3 Code installs for itself;
  # that command writes to /etc/systemd/system, which NixOS owns. See notes.md.
  flake.modules = {
    nixos.t3code-server = {
      config,
      lib,
      ...
    }: {
      # A cgroup's MemoryLow counts only as far as every parent grants it.
      systemd.slices.user.sliceConfig.MemoryLow = "3G";
      systemd.slices."user-" = {
        overrideStrategy = "asDropin";
        sliceConfig.MemoryLow = "3G";
      };
      # Never restarted by a switch (NixOS sets restartIfChanged = false), so
      # the OOM score starts to count at the next boot.
      systemd.services."user@" = {
        overrideStrategy = "asDropin";
        serviceConfig = {
          MemoryLow = "3G";
          # Without it the server's own unit may not go below the default.
          OOMScoreAdjust = -900;
        };
      };
      # Otherwise every user unit inherits the manager's score plus 100.
      systemd.user.settings.Manager.DefaultOOMScoreAdjust = 200;
      systemd.user.slices.app.sliceConfig.MemoryLow = "1536M";
      systemd.user.units."init.scope" = {
        overrideStrategy = "asDropin";
        text = ''
          [Scope]
          MemoryLow=256M
        '';
      };

      # The way in, when the rest is stuck. sshd sets its own OOM score, and a
      # lower one here would pass on to every program of an ssh session.
      systemd.slices.system.sliceConfig.MemoryLow = "512M";
      systemd.services.tailscaled.serviceConfig = {
        MemoryLow = "256M";
        OOMScoreAdjust = -900;
      };
      systemd.services.sshd = lib.mkIf config.services.openssh.enable {
        serviceConfig.MemoryLow = "256M";
      };
    };

    homeManager.t3code-server = {
      systemd.user.services.t3code.Service = {
        # One killed helper must not stop the server.
        OOMPolicy = "continue";
        OOMScoreAdjust = -900;
        MemoryLow = "1536M";
        CPUWeight = 1000;
        IOWeight = 1000;
      };
    };

    # `t3code` is the app, so a person works at this machine. T3 Code alone lets
    # its agents have all RAM but 4 GiB. Its limits sit on app-t3code-agents.slice
    # and are set at run time; these are on the parent, so the lower one counts.
    nixos.t3code = {
      # No MemoryHigh: above it the kernel slows down every agent in the slice, and
      # the one at fault never reaches the limit that would end it.
      systemd.user.slices.app-t3code.sliceConfig = {
        MemoryMax = "60%";
        # Or the agents go on in swap and slow everything down.
        MemorySwapMax = "25%";
      };
      systemd.user.slices.session.sliceConfig.MemoryLow = "1G";
    };
  };

  perSystem = {pkgs, ...}: {
    # A hog among the agents, in the slices T3 Code makes. Its own test and not
    # part of feature-t3code: it needs the app's limits and the server's unit.
    checks.t3code-memory = config.flake.featureTestLib.mkFeatureTest {
      inherit pkgs;
      feature = "t3code";
      provides = {};
      extraNixosModules = [
        ({lib, ...}: {
          virtualisation.memorySize = 3072;
          # NixOS tests stop the machine on any OOM; here one is the point.
          boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
          users.users.tester.linger = true;
          services.openssh.enable = true;
        })
      ];
      testScript = ''
        def user(command):
            return f"systemctl --user --machine=tester@ {command}"

        def show(unit, prop):
            return machine.succeed(user(f"show {unit} -p {prop} --value")).strip()

        def agent(name, command):
            # Like T3 Code: a scope in its slice, with the score it gives agents.
            machine.succeed(
                f"systemd-run --machine=tester@ --user --unit={name} --slice=app-t3code-agents-test.slice"
                f" -p OOMScoreAdjust=300 {command}"
            )

        machine.wait_for_unit("t3code.service", "tester")
        server = show("t3code.service", "MainPID")
        manager = machine.succeed("systemctl show user@$(id -u tester) -p MainPID --value").strip()

        with subtest("the server is protected, other programs are not"):
            assert show("t3code.service", "OOMPolicy") == "continue"
            assert machine.succeed(f"cat /proc/{server}/oom_score_adj").strip() == "-900"
            assert machine.succeed(f"cat /proc/{manager}/oom_score_adj").strip() == "-900"
            cgroup = show("t3code.service", "ControlGroup")
            # Every parent has to grant it.
            path = cgroup
            while path.count("/") >= 1 and path != "":
                low = int(machine.succeed(f"cat /sys/fs/cgroup{path}/memory.low").strip())
                assert low >= 1536 * 2**20, f"{path} grants only {low}"
                path = path.rsplit("/", 1)[0]
            machine.succeed("systemd-run --machine=tester@ --user --unit=ordinary ${pkgs.coreutils}/bin/sleep 1000")
            machine.succeed(user("is-active ordinary.service"))
            pid = show("ordinary.service", "MainPID")
            assert machine.succeed(f"cat /proc/{pid}/oom_score_adj").strip() == "200"

        with subtest("the agents have a limit of their own"):
            agent("quiet", "${pkgs.coreutils}/bin/sleep 1000")
            machine.succeed(user("is-active quiet.service"))
            # What T3 Code does when it starts: nearly all RAM.
            machine.succeed(user("set-property --runtime app-t3code-agents.slice MemoryHigh=2900M MemoryMax=3000M"))
            total = int(machine.succeed("awk '/^MemTotal/ {print $2 * 1024}' /proc/meminfo"))
            limit = int(show("app-t3code.slice", "MemoryMax"))
            assert 0.55 * total < limit < 0.65 * total, (limit, total)

        with subtest("an agent that takes all memory dies alone"):
            agent("hog", "${pkgs.python3Minimal}/bin/python3 -c 'x = [bytearray(2**20) for _ in range(10**6)]'")
            machine.wait_until_succeeds(
                "systemctl --user --machine=tester@ show hog.service -p Result --value | grep -qx oom-kill",
                timeout=120,
            )
            assert show("t3code.service", "MainPID") == server
            for unit in ["t3code", "quiet", "ordinary"]:
                assert show(f"{unit}.service", "ActiveState") == "active", unit
            machine.succeed("journalctl -k --grep 'Memory cgroup out of memory: Killed process .*python3'")
            machine.wait_for_open_port(22)
      '';
    };
  };
}
