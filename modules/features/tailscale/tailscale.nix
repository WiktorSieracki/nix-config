{
  flake.modules.nixos.tailscale = {
    services.tailscale = {
      enable = true;
      useRoutingFeatures = "client";
      # Let the wiktor user run `tailscale serve/funnel` without sudo:
      # t3code-server publishes itself on the tailnet with `tailscale serve`
      # from its user unit (see hosts/vps-nixos/notes.md for what breaks when
      # the operator is reset).
      extraSetFlags = ["--operator=wiktor"];
    };

    # Give up on a dead TCP connection after ~100 s instead of ~15 min (the
    # default 15). After a resume tailscaled can be left with a control
    # connection from an interface that no longer has the default route; it
    # reuses that until the kernel drops it, and the host shows as offline to
    # the whole tailnet meanwhile. See notes.md.
    boot.kernel.sysctl."net.ipv4.tcp_retries2" = 8;
  };

  flake.featureMeta.tailscale = {
    requires = [];
    kind = "service";
    provides = {
      units = ["tailscaled.service"];
      systemBins = ["tailscale"];
    };
  };

  # feature test: joining a tailnet needs a real auth key, so the daemon coming
  # up and the CLI being reachable is as far as a VM goes.
  flake.featureTests.tailscale.testScript = ''
    machine.succeed("test $(cat /proc/sys/net/ipv4/tcp_retries2) = 8")
  '';
}
