{
  # Keeps a laptop that lives on the charger from sitting at 100 %, which ages
  # the battery. Lifted for one charge from the menu, back by itself.
  flake.menuEntries.charge-limit = _: [
    {
      group = "System";
      label = "Charge to 100 % once";
      command = "sudo charge-limit full";
      terminal = true;
    }
  ];

  flake.modules.nixos.charge-limit = {pkgs, ...}: let
    charge-limit = pkgs.writeShellApplication {
      name = "charge-limit";
      runtimeInputs = [pkgs.coreutils pkgs.gnugrep];
      text = builtins.readFile ./charge-limit.sh;
    };
  in {
    environment.systemPackages = [charge-limit];

    systemd.services.charge-limit = {
      description = "Stop charging the battery at 80 %";
      wantedBy = ["multi-user.target"];
      # A switch must not end a full charge somebody asked for.
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${charge-limit}/bin/charge-limit limit";
      };
    };
    # Unplugged: the full charge is over.
    services.udev.extraRules = ''
      SUBSYSTEM=="power_supply", ATTR{type}=="Mains", ATTR{online}=="0", ACTION=="change", RUN+="${pkgs.systemd}/bin/systemctl start --no-block charge-limit.service"
    '';
  };

  flake.featureMeta.charge-limit = {
    kind = "cli";
    provides.systemBins = ["charge-limit"];
  };

  # feature test: no VM has such a battery, so the command runs on copies of the
  # files two kinds of laptop have. The kernel's test battery stands in for a
  # model without the setting, and for the charger being pulled.
  flake.featureTests.charge-limit = {
    extraNixosModules = [{boot.kernelModules = ["test_power"];}];
    testScript = ''
      with subtest("a battery without the setting is left alone"):
          machine.wait_until_succeeds("test -d /sys/class/power_supply/test_battery")
          out = machine.succeed("systemctl start charge-limit.service && charge-limit limit")
          assert "no battery" in out, out

      with subtest("only known words"):
          machine.fail("charge-limit")
          machine.fail("charge-limit 80")

      def battery(name, **files):
          machine.succeed(f"mkdir -p /tmp/{name}/BAT0")
          for file, value in files.items():
              machine.succeed(f"echo '{value}' > /tmp/{name}/BAT0/{file}")

      def run(name, word):
          return machine.succeed(f"CHARGE_LIMIT_SUPPLIES=/tmp/{name} charge-limit {word}")

      def read(name, file):
          return machine.succeed(f"cat /tmp/{name}/BAT0/{file}").strip()

      with subtest("Dell: the limit needs the mode Custom"):
          modes = "Trickle Fast [Standard] Adaptive Custom"
          battery("dell", capacity=60, charge_types=modes,
                  charge_control_start_threshold=50, charge_control_end_threshold=100)
          run("dell", "limit")
          assert read("dell", "charge_control_start_threshold") == "70"
          assert read("dell", "charge_control_end_threshold") == "80"
          assert read("dell", "charge_types") == "Custom"
          assert "stops at 80 %" in run("dell", "status")
          # The real file lists every mode again.
          battery("dell", charge_types="Trickle Fast Standard Adaptive [Custom]")
          run("dell", "full")
          assert read("dell", "charge_control_end_threshold") == "100"
          assert read("dell", "charge_types") == "Standard"

      with subtest("others: one threshold is enough"):
          battery("other", capacity=60, charge_control_end_threshold=100)
          run("other", "limit")
          assert read("other", "charge_control_end_threshold") == "80"
          run("other", "full")
          assert read("other", "charge_control_end_threshold") == "100"

      with subtest("pulling the charger brings the limit back"):
          def started():
              return machine.succeed("systemctl show charge-limit -p ExecMainStartTimestampMonotonic --value").strip()
          before = started()
          machine.succeed("echo off > /sys/module/test_power/parameters/ac_online")
          machine.wait_until_succeeds(
              f"test $(systemctl show charge-limit -p ExecMainStartTimestampMonotonic --value) != {before}",
              timeout=30,
          )
    '';
  };
}
