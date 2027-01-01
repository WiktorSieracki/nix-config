{
  # One read-only look at every machine: what needs attention, and the command
  # that helps. Idea: t3os-doctor (notes.md).
  flake.modules.nixos.doctor = {pkgs, ...}: {
    environment.systemPackages = [
      (pkgs.writeShellApplication {
        name = "doctor";
        runtimeInputs = [pkgs.git pkgs.openssh];
        text = ''exec ${pkgs.lib.getExe pkgs.python3Minimal} -I ${./doctor.py} "$@"'';
      })
    ];
  };

  flake.bundles.workstation.system = ["doctor"];

  flake.menuEntries.doctor = _: [
    {
      group = "System";
      label = "Check all machines";
      command = "doctor desktop laptop vps";
      terminal = true;
    }
  ];

  flake.featureMeta.doctor = {
    requires = [];
    kind = "cli";
    provides.systemBins = ["doctor"];
  };

  # feature test: a real machine without network, checked by an ordinary
  # account. What each check finds is covered by the unit tests below.
  flake.featureTests.doctor = {
    extraNixosModules = [
      {
        # Without a commit the version check would not even ask GitHub.
        system.configurationRevision = "0000000000000000000000000000000000000000";
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      }
    ];
    testScript = ''
      import json

      def doctor(expected):
          status, out = machine.execute("su - alice -c 'doctor --json'", timeout=60)
          print(out)
          assert status == expected, f"exit code {status}"
          [host] = json.loads(out)["hosts"]
          return host

      def texts(host):
          return [finding["text"] for finding in host["findings"]]

      machine.wait_for_unit("default.target", "alice")
      healthy = doctor(0)
      assert healthy["status"] == "ok", healthy
      # No network, no rights to the journal: said, not guessed.
      notes = "\n".join(texts(healthy))
      assert "GitHub did not answer" in notes and "memory not checked" in notes, notes
      assert "units not checked" not in notes and "restart not checked" not in notes, notes
      machine.succeed("su - alice -c doctor | grep -q 'nothing wrong'")

      machine.execute("systemd-run --wait --unit=doctor-test false")
      machine.execute("systemd-run --user --machine=alice@ --wait --unit=doctor-user-test /run/current-system/sw/bin/false")
      broken = doctor(1)
      assert "unit doctor-test.service failed" in texts(broken), broken
      assert "user unit doctor-user-test.service failed" in texts(broken), broken
    '';
  };

  perSystem = {pkgs, ...}: {
    checks.doctor-unit = pkgs.runCommand "doctor-unit" {nativeBuildInputs = [pkgs.python3 pkgs.git];} ''
      cp ${./doctor.py} doctor.py
      cp ${./test_doctor.py} test_doctor.py
      HOME=$PWD python3 -m unittest -v test_doctor 2>&1 | tee $out
    '';
  };
}
