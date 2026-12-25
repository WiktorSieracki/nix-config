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
        # Build cache only; images, containers and volumes are never collected.
        # Per account, "GB" means GiB (notes.md).
        builder.gc = {
          defaultReservedSpace = "10GB";
          defaultMaxUsedSpace = "10GB";
        };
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
      import json
      import re

      uid = machine.succeed("id -u tester").strip()
      user = f"sudo -u tester env XDG_RUNTIME_DIR=/run/user/{uid}"
      docker = f"{user} DOCKER_HOST=unix:///run/user/{uid}/docker.sock docker"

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

      # Build cache is capped (notes.md): the running daemon reports the limit
      # instead of the one BuildKit derives from the disk size.
      policy = machine.succeed(f"{docker} buildx inspect")
      for line in ["Reserved Space:   10GiB", "Max Used Space:   10GiB"]:
          line = " ".join(line.split())
          rules = [" ".join(l.split()) for l in policy.splitlines()]
          assert rules.count(line) == 3, policy

      # And GC enforces it on build cache only. 10 GiB doesn't fit in the VM,
      # so restart the daemon on a copy of its config with a tiny limit.
      machine.succeed(f"{docker} volume create keepvol")
      machine.succeed(
          f"{docker} run --rm -v keepvol:/data -v /nix/store:/nix/store:ro"
          " -v /run/current-system/sw/bin:/bin:ro scratchimg /bin/sh -c 'echo precious > /data/f'"
      )
      unit = machine.succeed(f"{user} systemctl --user cat docker.service")
      command = re.search(r"^ExecStart=(.*--config-file=(\S+))$", unit, re.M)
      assert command, unit
      conf = json.loads(machine.succeed(f"cat {command[2]}"))
      for key in ["defaultReservedSpace", "defaultMaxUsedSpace"]:
          conf["builder"]["gc"][key] = "30MB"
      machine.succeed(f"echo '{json.dumps(conf)}' > /tmp/daemon.json")
      dropin = f"/run/user/{uid}/systemd/user/docker.service.d"
      execstart = command[1].replace(command[2], "/tmp/daemon.json")
      machine.succeed(
          f"{user} mkdir -p {dropin}",
          f"printf '[Service]\\nExecStart=\\nExecStart=%s\\n' '{execstart}' > {dropin}/gc.conf",
          f"{user} systemctl --user daemon-reload",
          f"{user} systemctl --user restart docker.service",
      )

      def build(name, output):
          machine.succeed(
              f"mkdir -p /tmp/{name} && head -c 10M /dev/urandom > /tmp/{name}/blob"
              f" && printf 'FROM scratch\\nCOPY blob /{name}\\n' > /tmp/{name}/Dockerfile"
              f" && chmod -R a+rX /tmp/{name}",
              f"{docker} buildx build {output} /tmp/{name}",
          )

      def cache_mb():
          # "Private" is what no image shares; the cap applies to that.
          total = machine.succeed(f"{docker} buildx du | grep '^Private:'").split()[1]
          size = re.fullmatch(r"([0-9.]+)([kMG]?B)", total)
          assert size, total
          value, unit = size.groups()
          return float(value) * {"B": 1e-6, "kB": 1e-3, "MB": 1, "GB": 1e3}[unit]

      build("keepimg", "-t keepimg --load")
      for i in range(8):
          build(f"layer{i}", "--output type=cacheonly")
      before = cache_mb()
      assert before > 80, before
      # GC runs after builds, at most once a minute. 30MB means MiB here.
      with machine.nested("waiting for build cache GC"):
          retry(lambda _: cache_mb() < 32, timeout_seconds=300)
      machine.log(f"build cache: {before} MB -> {cache_mb()} MB")
      # Least recently used goes first: the last build is still a cache hit.
      for name, hit in [("layer7", True), ("layer0", False)]:
          progress = machine.succeed(
              f"{docker} buildx build --progress=plain --output type=cacheonly /tmp/{name} 2>&1"
          )
          assert ("CACHED" in progress) == hit, progress
      machine.succeed(f"{docker} image inspect keepimg scratchimg")
      machine.succeed(f"{docker} volume inspect keepvol")
      out = machine.succeed(
          f"{docker} run --rm -v keepvol:/data -v /nix/store:/nix/store:ro"
          " -v /run/current-system/sw/bin:/bin:ro scratchimg /bin/cat /data/f"
      )
      assert "precious" in out, out

      # A system account's instance must skip the unit, not start-and-fail it.
      machine.wait_for_unit("default.target", "sysacct")
      info = machine.get_unit_info("docker.service", "sysacct")
      assert info["ConditionResult"] == "no", info["ConditionResult"]
      assert info["ActiveState"] == "inactive", info["ActiveState"]
    '';
  };
}
