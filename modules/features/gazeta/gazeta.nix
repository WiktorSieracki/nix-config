let
  port = 3774;
in {
  # The weekly newsletter (~/Projects/gazeta on the VPS), readable on the tailnet
  # at https://<host>.<tailnet>.ts.net/gazeta/.
  #
  # Tailscale could serve the directory itself, but one filesystem path in the
  # serve config makes tailscaled refuse *every* later change by the operator,
  # and T3 Code (feature `t3code-server`) publishes itself as the operator. So
  # the files go through a web server on loopback. See notes.md.
  flake.modules = {
    homeManager.gazeta = {
      lib,
      pkgs,
      ...
    }: {
      systemd.user.services.gazeta = {
        Unit.Description = "Web server for the newsletter in ~/Projects/gazeta";
        Service = {
          ExecStart = "${lib.getExe pkgs.darkhttpd} %h/Projects/gazeta/public --addr 127.0.0.1 --port ${toString port} --no-listing";
          Restart = "on-failure";
          RestartSec = 30;
        };
        Install.WantedBy = ["default.target"];
      };
    };

    nixos.gazeta = {
      config,
      lib,
      pkgs,
      hostUsers ? {},
      ...
    }: {
      # As in `syncthing`: without lingering the user service stops at logout.
      users.users =
        lib.genAttrs
        (lib.filter (u: builtins.elem "gazeta" hostUsers.${u}) (builtins.attrNames hostUsers))
        (_: {linger = true;});

      # As root, so it can also replace a path somebody published by hand.
      systemd.services.gazeta-publish = {
        description = "Publish the newsletter on the tailnet";
        wantedBy = ["multi-user.target"];
        wants = ["tailscaled.service"];
        after = ["tailscaled.service"];
        # The tailnet may come up much later than tailscaled: keep trying.
        startLimitIntervalSec = 0;
        serviceConfig = {
          # Not oneshot: that would hold multi-user.target back until the tailnet
          # is up. The client waits for a person when the tailnet has Serve
          # turned off, hence the timeout.
          Type = "exec";
          RemainAfterExit = true;
          ExecStart = "${lib.getExe' pkgs.coreutils "timeout"} 30 ${lib.getExe config.services.tailscale.package} serve --bg --https=443 --set-path=/gazeta/ http://127.0.0.1:${toString port}";
          Restart = "on-failure";
          RestartSec = 30;
          # Attempts made before the tailnet is up are not failures to report.
          RestartMode = "direct";
        };
      };
    };
  };

  flake.featureMeta.gazeta = {
    requires = ["tailscale"];
    kind = "service";
    provides.userUnits = ["gazeta.service"];
  };

  # feature test: a real tailnet, run by headscale inside the VM. The machine
  # joins it only after the first attempt to publish has failed.
  flake.featureTests.gazeta = {
    extraNixosModules = [
      ({
        lib,
        pkgs,
        ...
      }: {
        environment.systemPackages = [pkgs.curl];
        systemd.tmpfiles.rules = [
          # Each parent by itself: tmpfiles refuses to go through one that root owns.
          "d /home/tester/Projects 0755 tester users -"
          "d /home/tester/Projects/gazeta 0755 tester users -"
          "d /home/tester/Projects/gazeta/public 0755 tester users -"
          "f /home/tester/Projects/gazeta/public/index.html 0644 tester users - newsletter"
          "d /srv/old 0755 root root -"
        ];
        # headscale has no certificates to give out, hence plain HTTP.
        systemd.services.gazeta-publish.serviceConfig = {
          ExecStart = lib.mkForce "${lib.getExe pkgs.tailscale} serve --bg --http=80 --set-path=/gazeta/ http://127.0.0.1:${toString port}";
          RestartSec = lib.mkForce 2;
        };
        services.headscale = {
          enable = true;
          port = 8080;
          settings = {
            server_url = "http://127.0.0.1:8080";
            dns = {
              base_domain = "test.internal";
              nameservers.global = ["127.0.0.1"];
            };
            derp = {
              urls = [];
              # Never dialled: the machine only talks to itself.
              paths = [
                (pkgs.writeText "derp.yaml" ''
                  regions:
                    900:
                      regionid: 900
                      regioncode: test
                      regionname: Test
                      nodes:
                        - name: 900a
                          regionid: 900
                          hostname: derp.invalid
                '')
              ];
            };
          };
        };
      })
    ];
    testScript = ''
      machine.wait_until_succeeds("test $(systemctl show -P NRestarts gazeta-publish) -ge 1", timeout=30)

      machine.wait_for_unit("headscale.service")
      machine.wait_until_succeeds("headscale users create test", timeout=30)
      key = machine.succeed("headscale preauthkeys create --user 1").strip().splitlines()[-1]
      machine.succeed(f"tailscale up --login-server http://127.0.0.1:8080 --auth-key {key} --operator tester --timeout 30s")

      # Nothing but its own retries publishes the page now.
      page = "curl -sf http://machine.test.internal/gazeta/ --resolve machine.test.internal:80:$(tailscale ip -4)"
      machine.wait_until_succeeds(f"{page} | grep -q newsletter", timeout=30)

      # What was on the VPS: a path published by hand, after which the operator
      # may change nothing. Publishing again replaces it and lifts that.
      operator = "su - tester -c 'tailscale serve --bg --http=80 http://127.0.0.1:3773' 2>&1"
      machine.succeed("tailscale serve --bg --http=80 --set-path=/gazeta /srv/old")
      print(machine.fail(operator))
      machine.succeed("systemctl restart gazeta-publish.service")
      machine.wait_until_succeeds(operator, timeout=20)
      print(machine.succeed("tailscale serve status"))
      machine.succeed(f"{page} | grep -q newsletter")
    '';
  };
}
