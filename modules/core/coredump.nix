{config, ...}: {
  # One crashing program must not fill the disk. systemd-coredump streams the
  # whole core to disk before it compresses it and reads the stack trace, and
  # an Electron app's core is tens of GB of zeros (notes: coredump.md).
  # The larger of the two limits bounds that write, so both are set.
  flake.modules.nixos.nixos.systemd.coredump.settings.Coredump = {
    ProcessSizeMax = "4G";
    ExternalSizeMax = "4G";
  };

  # Guards the bound on the temporary write, and that a crash below it still
  # gets the stack trace the crash-report feature reads.
  perSystem = {pkgs, ...}: let
    # crash <MiB>: that much address space with one touched page, then abort.
    # All of it lands in the core, and none of it costs memory.
    crash = pkgs.writeCBin "crash" ''
      #include <stdlib.h>
      #include <sys/mman.h>
      __attribute__((noinline)) void innermost(void) { abort(); }
      int main(int argc, char **argv) {
        size_t len = (size_t)atol(argv[1]) << 20;
        char *p = mmap(0, len, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
        if (p == MAP_FAILED) return 1;
        p[0] = 1;
        innermost();
      }
    '';
  in {
    checks.coredump-limits = pkgs.testers.runNixOSTest {
      name = "coredump-limits";
      nodes.machine = {
        imports = [config.flake.modules.nixos.nixos];
        # Room for a 6 GiB core, so that without the limit the test fails on
        # its assertion and not on a full disk.
        virtualisation.diskSize = 9216;
        environment.systemPackages = [crash pkgs.zstd];
      };
      testScript = ''
        DUMPS = "/var/lib/systemd/coredump"
        ENTRY = "journalctl -q MESSAGE_ID=fc2e22bc6ee647b6b90729ab34a250b1 COREDUMP_COMM=crash -o cat"

        def crash(mib):
            machine.succeed(f"journalctl --rotate; journalctl --vacuum-time=1s; rm -f {DUMPS}/*")
            machine.fail(f"systemd-run --wait -q -p LimitCORE=infinity crash {mib}")
            machine.wait_until_succeeds(f"{ENTRY} | grep -q .", timeout=600)

        def core_bytes():
            return int(machine.succeed(f"zstd -dc {DUMPS}/core.crash.* | wc -c"))

        machine.wait_for_unit("multi-user.target")

        with subtest("an ordinary crash keeps its stack trace"):
            crash(1024)
            trace = machine.succeed(ENTRY)
            assert "innermost" in trace and "main" in trace, trace
            assert core_bytes() > 1 << 30

        with subtest("a huge core is cut at the limit"):
            crash(6144)
            size = core_bytes()
            assert size <= 4 << 30, f"systemd-coredump wrote {size} bytes"
      '';
    };
  };
}
