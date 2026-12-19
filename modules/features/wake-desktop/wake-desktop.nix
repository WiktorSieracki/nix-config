{
  # Client side of remote power-on: `wake-desktop` asks the always-home relay
  # (the old Galaxy A71, Termux sshd on :8022, tailnet name `galaxy-a71`) to
  # broadcast a magic packet for desktopNixos, then waits until the desktop
  # answers on the tailnet. The desktop side is the `wake-on-lan` feature; the
  # relay setup lives in its notes.md.
  #
  # Which key is used is whatever the account's default ssh identity is: on
  # the VPS that key is restricted on the relay to `command=wake`, the
  # personal key (laptop) gets a shell and runs `bin/wake` explicitly — the
  # same command line works for both.
  flake.modules.nixos.wake-desktop = {
    # Pin the relay's Termux host key so the first `wake-desktop` from a fresh
    # host does not stop at a TOFU prompt (and a swapped relay is refused).
    programs.ssh.knownHosts.galaxy-a71 = {
      hostNames = ["[galaxy-a71]:8022" "[100.73.164.82]:8022"];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII2zbojIhbOhXnBwY+EaNR3YwTsC0R8QZYJ3Rm+SR4Km";
    };
  };

  flake.modules.homeManager.wake-desktop = {pkgs, ...}: {
    home.packages = [
      (pkgs.writeShellApplication {
        name = "wake-desktop";
        runtimeInputs = [pkgs.openssh pkgs.iputils pkgs.coreutils];
        text = ''
          relay=''${WAKE_RELAY:-galaxy-a71}
          target=''${WAKE_TARGET:-desktopnixos}
          timeout=''${WAKE_TIMEOUT:-180}

          if [ "''${1:-}" = "--help" ]; then
            echo "usage: wake-desktop [--no-wait]"
            echo "  Sends a magic packet via $relay and waits up to ''${timeout}s for $target."
            exit 0
          fi

          if ping -c1 -W2 "$target" >/dev/null 2>&1; then
            echo "$target is already up"
            exit 0
          fi

          ssh -o BatchMode=yes -o ConnectTimeout=15 -p 8022 "$relay" bin/wake

          [ "''${1:-}" = "--no-wait" ] && exit 0

          echo "waiting up to ''${timeout}s for $target..."
          start=$(date +%s)
          while [ $(( $(date +%s) - start )) -lt "$timeout" ]; do
            if ping -c1 -W2 "$target" >/dev/null 2>&1; then
              echo "$target is up after $(( $(date +%s) - start ))s"
              exit 0
            fi
            sleep 3
          done
          echo "$target did not come up within ''${timeout}s" >&2
          exit 1
        '';
      })
    ];
  };

  flake.featureMeta.wake-desktop = {
    requires = [];
    kind = "cli";
    provides = {
      userBins = ["wake-desktop"];
      files = ["/etc/ssh/ssh_known_hosts"];
    };
  };

  # The relay and the tailnet are not reachable from a test VM, so assert the
  # parts that are local: the pinned host key, the help path, and that an
  # unreachable relay makes the command fail instead of "succeeding".
  flake.featureTests.wake-desktop.testScript = ''
    machine.succeed("grep -q '\\[galaxy-a71\\]:8022.*AAAAII2zbojIhbOhXnBwY' /etc/ssh/ssh_known_hosts")
    machine.succeed("su - tester -c 'wake-desktop --help' | grep -q galaxy-a71")
    machine.fail("su - tester -c 'WAKE_RELAY=127.0.0.1 WAKE_TARGET=192.0.2.1 wake-desktop --no-wait'")
  '';
}
