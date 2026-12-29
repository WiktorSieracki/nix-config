{
  # Sunshine: streams this machine's screen, sound and input to a paired
  # Moonlight client (feature `moonlight`), good enough for games. How to pair
  # and who gets in: notes.md.
  flake.modules = {
    nixos.sunshine = {
      config,
      pkgs,
      ...
    }: let
      # NVENC needs the CUDA build; without it Sunshine falls back to encoding
      # on the CPU. Prebuilt on cache.nixos-cuda.org (substituter: nvidia.nix).
      hasNvidia = builtins.elem "nvidia" config.services.xserver.videoDrivers;

      # Detached, so quitting the stream leaves the game running.
      minecraft = pkgs.writeShellScript "stream-minecraft" ''
        exec "/etc/profiles/per-user/$(${pkgs.coreutils}/bin/id -un)/bin/ModrinthApp"
      '';
    in {
      services.sunshine = {
        enable = true;
        package = pkgs.sunshine.override {cudaSupport = hasNvidia;};
        # Per account instead, see the home-manager part: two accounts would
        # fight over the ports.
        autoStart = false;
        # Nothing for the LAN. Tailscale accepts everything on its own interface.
        openFirewall = false;
        settings = {
          sunshine_name = config.networking.hostName;
          # niri and sway speak wlr-screencopy; needs no CAP_SYS_ADMIN.
          capture = "wlr";
          upnp = "disabled";
          # The page that pairs devices answers to this machine only.
          origin_web_ui_allowed = "pc";
        };
        applications.apps = [
          {
            name = "Minecraft";
            detached = ["${minecraft}"];
          }
          {name = "Desktop";}
        ];
      };
    };

    homeManager.sunshine = {config, ...}: {
      xdg.configFile."systemd/user/graphical-session.target.wants/sunshine.service".source =
        config.lib.file.mkOutOfStoreSymlink "/etc/systemd/user/sunshine.service";
    };
  };

  flake.featureMeta.sunshine = {
    # niri: `capture = "wlr"`. modrinth: the "Minecraft" entry starts it.
    requires = ["desktop" "niri" "modrinth"];
    kind = "gui";
    provides = {
      systemBins = ["sunshine"];
      files = ["/etc/systemd/user/sunshine.service"];
    };
  };

  # feature test: no GPU and no session to capture in the VM, but the server
  # comes up without either and must serve its app list to nobody unpaired.
  flake.featureTests.sunshine = {
    extraNixosModules = [{users.users.tester.linger = true;}];
    testScript = ''
      machine.wait_for_unit("default.target", "tester")
      machine.succeed("test -e /home/tester/.config/systemd/user/graphical-session.target.wants/sunshine.service")

      conf = machine.succeed("grep -o '/nix/store/[^ \"]*sunshine.conf' /etc/systemd/user/sunshine.service").strip()
      apps = machine.succeed(f"cat $(sed -n 's/^file_apps *= *//p' {conf})")
      script = machine.succeed(f"grep -o '/nix/store/[^\"]*stream-minecraft' $(sed -n 's/^file_apps *= *//p' {conf})").strip()
      assert '"Desktop"' in apps, apps
      machine.succeed(f"test -x {script}")
      machine.succeed("test -x /etc/profiles/per-user/tester/bin/ModrinthApp")

      machine.succeed("systemctl --user --machine=tester@ start sunshine.service")
      machine.wait_for_open_port(47989)
      machine.succeed("curl -sf http://127.0.0.1:47989/serverinfo | grep -q '<PairStatus>0</PairStatus>'")
      machine.fail("curl -s http://127.0.0.1:47989/applist | grep -q Minecraft")
      # The firewall stays closed on ordinary interfaces.
      machine.fail("iptables -S nixos-fw | grep -E '47989|47990'")
    '';
  };
}
