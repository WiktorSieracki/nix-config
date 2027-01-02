{config, ...}: let
  # Nobody sits at the VPS, and it can only be reached while it runs. So it
  # restarts itself instead of waiting for somebody to open the provider's panel.
  selfRestart = {
    boot.kernel.sysctl = {
      # Seconds after a panic. 0, the default, means: stay down.
      "kernel.panic" = 10;
      # An oops leaves the kernel in an unknown state. A server loses nothing by
      # starting again; a workstation would lose open work.
      "kernel.panic_on_oops" = 1;
    };
    systemd.settings.Manager = {
      # PID 1 has to answer the hardware watchdog in this time. Below the 30 s
      # the VPS's device (iTCO_wdt) starts with.
      RuntimeWatchdogSec = "20s";
      # The same for a shutdown that hangs (default 10 min).
      RebootWatchdogSec = "2min";
    };
  };

  # Hosts with somebody in front of them.
  attended = ["desktopNixos" "laptopNixos"];
  restartsItself = host: let
    c = config.flake.nixosConfigurations.${host}.config;
    sysctl = name: toString (c.boot.kernel.sysctl.${name} or 0);
  in
    sysctl "kernel.panic" != "0" || sysctl "kernel.panic_on_oops" != "0" || c.systemd.settings.Manager ? RuntimeWatchdogSec;
in {
  flake.modules.nixos."hosts/vpsNixos" = selfRestart;

  perSystem = {pkgs, ...}: {
    checks.vps-self-restart = pkgs.testers.runNixOSTest {
      name = "vps-self-restart";
      nodes.machine = {
        imports = [
          config.flake.modules.nixos.nixos
          selfRestart
          {
            # An automatic restart throws away unsaved work (notes.md).
            assertions =
              map (host: {
                assertion = !(restartsItself host);
                message = "${host} has a person in front of it and must not restart by itself";
              })
              attended;
          }
        ];
        # A watchdog that resets the machine, as on a real one.
        virtualisation.qemu.options = ["-device i6300esb" "-action watchdog=reset"];
        boot.kernelModules = ["i6300esb"];
      };
      testScript = ''
        def boot_id():
            return machine.succeed("cat /proc/sys/kernel/random/boot_id").strip()

        def restarts_after(what):
            before = boot_id()
            # The command never returns, so it runs in the background.
            machine.execute(f"(sleep 1; {what}) >&2 &", check_return=False)
            machine.connected = False
            machine.connect()
            machine.wait_for_unit("multi-user.target")
            assert boot_id() != before, "still the same boot"

        machine.start(allow_reboot=True)
        machine.wait_for_unit("multi-user.target")
        machine.succeed("test $(cat /proc/sys/kernel/panic) = 10")
        machine.succeed("systemctl show -p RuntimeWatchdogUSec --value | grep -qx 20s")
        machine.wait_until_succeeds("systemctl show -p WatchdogDevice --value | grep -q /dev/watchdog", timeout=60)

        with subtest("a normal reboot works"):
            machine.reboot()
            machine.wait_for_unit("multi-user.target")

        with subtest("a kernel panic restarts the machine"):
            restarts_after("echo c > /proc/sysrq-trigger")

        with subtest("a hanging PID 1 restarts the machine"):
            # PID 1 catches its own crash and freezes instead of ending.
            restarts_after("kill -SEGV 1")
      '';
    };
  };
}
