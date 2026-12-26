let
  # libfprint with the community driver for the Goodix 27c6:538d reader, which
  # neither upstream nor Dell's proprietary driver supports. Same base version
  # as nixpkgs, so the build recipe is reused and only the source differs.
  # The reader has to be prepared once, see notes.md.
  libfprintFor = pkgs:
    pkgs.libfprint.overrideAttrs {
      pname = "libfprint-goodix-538d";
      version = "1.94.100-goodix538d.2";
      src = pkgs.fetchFromGitHub {
        owner = "lbssousa";
        repo = "libfprint";
        rev = "95a18efbdaf3db61ee73fc082be5d957b180fc8a";
        hash = "sha256-N41CVRuvVg65FN+4YR4dky6pVcXoAf+SBvkj9ImyHyo=";
      };
    };
  fprintdFor = pkgs: pkgs.fprintd.override {libfprint = libfprintFor pkgs;};
in {
  flake.modules.nixos.fingerprint = {pkgs, ...}: {
    services.fprintd = {
      enable = true;
      package = fprintdFor pkgs;
      # Off by default and switched on per service below. Logging in stays on
      # the password: it is what unlocks the login keyring.
      enablePam = false;
    };

    security.pam.services = {
      sudo.fprintAuth = true;
      polkit-1.fprintAuth = true;
      # noctalia's lock screen uses `login` unless told otherwise; a service of
      # its own keeps the fingerprint out of the real login.
      noctalia = {
        fprintAuth = true;
        # Keep listening for as long as the screen is locked, not 30 seconds.
        rules.auth.fprintd.settings.timeout = -1;
      };
    };
    environment.sessionVariables.NOCTALIA_PAM_SERVICE = "noctalia";
  };

  # One-time preparation of the reader, and again if Windows takes it back:
  # `sudo $(nix build .#fingerprint-prepare --print-out-paths)/bin/fingerprint-prepare status`.
  # Not installed anywhere: it can erase the sensor's firmware.
  perSystem = {pkgs, ...}: {
    packages.fingerprint-prepare = let
      python = pkgs.python3.withPackages (p: [p.pyusb p.crcmod p.pycryptodome p.crccheck p.python-periphery p.spidev]);
      dump = pkgs.fetchFromGitHub {
        owner = "goodix-fp-linux-dev";
        repo = "goodix-fp-dump";
        rev = "cc43bb3b3154a0bccc0412ae024013c7e1923139";
        fetchSubmodules = true;
        hash = "sha256-AVq2PZe0iv9Mh8+XRr/vbZsbvDIrPKD90Xdu9lXs8p0=";
      };
    in
      pkgs.writeShellApplication {
        name = "fingerprint-prepare";
        text = ''
          export GOODIX_FP_DUMP=${dump} PYTHONDONTWRITEBYTECODE=1
          exec ${pkgs.systemd}/bin/systemd-inhibit --what=sleep:shutdown:handle-lid-switch --why="fingerprint reader" \
            ${python}/bin/python ${./prepare.py} "$@"
        '';
        # The whole sequence against a simulated sensor, failures included.
        derivationArgs.postCheck = ''
          GOODIX_FP_DUMP=${dump} PYTHONDONTWRITEBYTECODE=1 ${python}/bin/python ${./.}/prepare_test.py
        '';
      };
  };

  flake.cachePackages.fprintd-goodix-538d = fprintdFor;

  flake.featureMeta.fingerprint = {
    # Not `service`: fprintd starts on demand over D-Bus and stops when idle, so
    # there is no unit to wait for.
    kind = "cli";
    provides = {
      systemBins = ["fprintd-enroll" "fprintd-verify"];
      files = ["/etc/pam.d/noctalia"];
    };
  };

  # feature test: libfprint's virtual reader stands in for the hardware, so the
  # whole path fprintd -> PAM is real. The Goodix driver itself needs the sensor.
  flake.featureTests.fingerprint = {
    extraNixosModules = [
      ({pkgs, ...}: {
        environment.systemPackages = [pkgs.pamtester pkgs.socat];
        systemd.services.fprintd.environment.FP_VIRTUAL_DEVICE = "/var/lib/fprint/virtual.sock";
        users.users.tester = {
          isNormalUser = true;
          password = "correct-horse";
        };
      })
    ];
    testScript = ''
      def scan(finger):
          # Retried until something waits for a finger.
          machine.wait_until_succeeds(
              f"echo 'SCAN {finger}' | socat -t2 - UNIX-CONNECT:/var/lib/fprint/virtual.sock", timeout=30
          )

      # The driver this feature exists for is in the library fprintd loads.
      lib = machine.succeed("ldd $(systemctl cat fprintd | sed -n 's/^ExecStart=//p' | tail -1) | grep -o '/nix/store/[^ ]*libfprint-2.so[^ ]*'").strip()
      machine.succeed(f"grep -q goodixtls53xd {lib}")

      # Fingerprint where it was asked for, and nowhere near the login keyring.
      for service in ["sudo", "polkit-1", "noctalia"]:
          machine.succeed(f"grep -q pam_fprintd.so /etc/pam.d/{service}")
      for service in ["login", "su", "sshd"]:
          machine.fail(f"grep -q pam_fprintd.so /etc/pam.d/{service}")

      machine.succeed("systemd-run --unit=enroll --remain-after-exit $(command -v fprintd-enroll) -f right-index-finger tester")
      machine.wait_for_file("/var/lib/fprint/virtual.sock")
      for _ in range(5):
          scan("right")
          machine.sleep(1)
      machine.wait_until_succeeds("journalctl -u enroll | grep enroll-completed", timeout=30)

      def unlock(unit, finger, password):
          machine.succeed(
              f"systemd-run --unit={unit} --remain-after-exit -E PATH=$PATH sh -c "
              f"'(sleep 12; echo {password}) | stdbuf -o0 pamtester noctalia tester authenticate'"
          )
          machine.wait_until_succeeds(f"journalctl -u {unit} | grep -i finger", timeout=30)
          for _ in range(3 if finger != "right" else 1):
              scan(finger)
              machine.sleep(1)
          machine.wait_until_succeeds(f"journalctl -u {unit} | grep -E 'successfully authenticated|Authentication fail'", timeout=60)
          return machine.succeed(f"journalctl -u {unit}")

      assert "successfully" in unlock("good", "right", "wrong"), "enrolled finger must unlock"
      assert "successfully" not in unlock("bad", "stranger", "wrong"), "another finger must not unlock"
      assert "successfully" in unlock("fallback", "stranger", "correct-horse"), "the password must still work"
    '';
  };
}
