{
  flake.modules.nixos.docker = {lib, ...}: {
    virtualisation.docker.rootless = {
      enable = true;
      setSocketVariable = true;
      # slirp4netns already runs at MTU 65520; bridges default to 1500, which
      # caps container -> host traffic around 1 Gbit/s (notes.md). `mtu` covers
      # the default bridge, `default-network-opts` user-defined and compose
      # networks.
      daemon.settings = {
        mtu = 65520;
        default-network-opts.bridge."com.docker.network.driver.mtu" = "65520";
      };
    };
    # GPU access in containers is CDI (nvidia.nix), not `enableNvidia`, whose
    # assertion was the only reason for 32-bit drivers here (notes.md).

    # The daemon is a user unit wanted by default.target in *every* user's
    # systemd instance, and nixpkgs only excludes root. System accounts get
    # an instance too — the SDDM greeter runs one — and have no subuid range
    # for rootlesskit to map, so each greeter login tried the daemon, failed,
    # and retried until the start limit (measured: 12 failed starts as `sddm`
    # in two weeks). `@system` covers root as well.
    systemd.user.services.docker.unitConfig.ConditionUser = lib.mkForce "!@system";
  };

  # Rootless Docker daemon (user-level systemd service). No user dep because
  # `virtualisation.docker.rootless` does not scope itself to a named user at
  # the NixOS level — any ordinary account runs its own daemon instance.
  flake.featureMeta.docker = {
    requires = [];
    kind = "service";
    provides = {
      systemBins = ["docker"];
      userUnits = ["docker.service"];
    };
  };

  # feature test: `provides` waits for the tester's daemon; the script then
  # runs a container through it and checks that a system account's instance
  # leaves the unit alone.
  flake.featureTests.docker = {
    extraNixosModules = [
      ({config, ...}: {
        # Checked at eval time: this VM has no graphics, so the drivers would
        # not show up in it. They cost over 1 GiB on a real host (notes.md).
        assertions = [
          {
            assertion = !config.hardware.graphics.enable32Bit;
            message = "docker must not turn on 32-bit graphics drivers";
          }
        ];

        # Stands in for the greeter: a system account whose systemd instance
        # is up (lingering) without anyone logging in.
        users.groups.sysacct = {};
        users.users.sysacct = {
          isSystemUser = true;
          group = "sysacct";
          home = "/var/lib/sysacct";
          createHome = true;
          linger = true;
        };
      })
    ];
    testScript = ''
      uid = machine.succeed("id -u tester").strip()
      docker = (
          f"sudo -u tester env XDG_RUNTIME_DIR=/run/user/{uid}"
          f" DOCKER_HOST=unix:///run/user/{uid}/docker.sock docker"
      )

      # No registry in the VM: an empty image with the host's store mounted in
      # is enough to prove the daemon can start a container.
      machine.succeed(f"tar c --files-from /dev/null | {docker} import - scratchimg")
      out = machine.succeed(
          f"{docker} run --rm -v /nix/store:/nix/store:ro -v /run/current-system/sw/bin:/bin:ro"
          " scratchimg /bin/sh -c 'echo container-uid=$(id -u)'"
      )
      assert "container-uid=0" in out, out
      # Bridges match slirp4netns's MTU, on the default and a user network.
      machine.succeed(f"{docker} network create usernet")
      for network in ["bridge", "usernet"]:
          mtu = machine.succeed(
              f"{docker} run --rm --network {network} -v /nix/store:/nix/store:ro"
              " -v /run/current-system/sw/bin:/bin:ro scratchimg /bin/cat /sys/class/net/eth0/mtu"
          ).strip()
          assert mtu == "65520", f"{network}: {mtu}"
      # Rootless: the daemon belongs to the tester, not to root.
      machine.succeed(f"{docker} info --format '{{{{.SecurityOptions}}}}' | grep -q rootless")

      # A system account's instance must skip the unit, not start-and-fail it.
      machine.wait_for_unit("default.target", "sysacct")
      info = machine.get_unit_info("docker.service", "sysacct")
      assert info["ConditionResult"] == "no", info["ConditionResult"]
      assert info["ActiveState"] == "inactive", info["ActiveState"]
    '';
  };
}
