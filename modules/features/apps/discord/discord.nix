let
  # nixpkgs' Discord wrapper only appends the Ozone/Wayland flags when
  # NIXOS_OZONE_WL is set; without it Electron falls back to X11 and screen
  # sharing captures a dead XWayland root window. Bake the variable into the
  # package so both the niri bind and the .desktop entry (Exec=Discord, resolved
  # off PATH) get a Wayland-native session. See notes.md.
  #
  # nixpkgs runs Discord in an FHS sandbox whose bwrap gets --die-with-parent.
  # niri starts programs through a helper process that exits right away, so
  # Discord would be killed within a second. Same fix as pokexgames and todoist.
  mkDiscord = pkgs:
    pkgs.symlinkJoin {
      name = "discord-wayland";
      paths = [
        (pkgs.discord.override {
          buildFHSEnv = args: pkgs.buildFHSEnv (args // {dieWithParent = false;});
        })
      ];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        wrapProgram $out/bin/Discord --set NIXOS_OZONE_WL 1
      '';
      meta = pkgs.discord.meta // {mainProgram = "Discord";};
    };
in {
  flake.niriBinds.discord = {
    pkgs,
    lib,
  }: {
    "Mod+D" = _: {
      props."hotkey-overlay-title" = "Open Discord";
      content."spawn" = ["${lib.getExe (mkDiscord pkgs)}"];
    };
  };

  flake.modules.nixos.discord = {pkgs, ...}: {
    environment.systemPackages = [(mkDiscord pkgs)];
  };

  flake.featureMeta.discord = {
    requires = ["desktop"];
    kind = "gui";
    # Binary is `Discord` (capital D).
    provides.systemBins = ["Discord"];
  };

  # feature test: nixpkgs.config.allowUnfree is already true in the outer perSystem pkgs
  # (parts.nix), so no extra module is needed. `provides` covers the binary; the
  # script guards the wrapper on top of it.
  flake.featureTests.discord = {
    testScript = ''
      # Screen sharing is dead-on-arrival unless Electron runs Wayland-native,
      # so guard the wrapper that flips it on.
      machine.succeed("grep -q NIXOS_OZONE_WL $(command -v Discord)")

      # Discord has to outlive the process that started it, as under niri.
      # Not a `launch` test: without a network Discord never shows its window.
      import time
      renderer = "pgrep -u probe -f 'Discord.*--type=renderer'"
      machine.succeed("Xvfb :7 >/dev/null 2>&1 &")
      machine.succeed("su - probe -c 'DISPLAY=:7 launch-parent >/tmp/discord.log 2>&1 &'")
      try:
          machine.wait_until_succeeds(renderer, timeout=90)
          machine.succeed("kill -9 $(cat /tmp/launch-parent.pid)")
          time.sleep(3)
          machine.succeed(renderer)
      except Exception:
          print(machine.execute("tail -40 /tmp/discord.log")[1])
          raise
    '';
    extraNixosModules = [
      ({pkgs, ...}: {
        users.users.probe.isNormalUser = true;
        environment.systemPackages = [
          pkgs.xorg-server # Xvfb
          (pkgs.writeShellScriptBin "launch-parent" ''
            echo $$ > /tmp/launch-parent.pid
            Discord &
            exec sleep infinity
          '')
        ];
      })
    ];
  };
}
