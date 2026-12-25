{
  # Moonlight: plays what the desktop streams (feature `sunshine`). The launcher
  # entry goes straight into Minecraft; the app itself is there for the rest.
  flake.modules.homeManager.moonlight = {pkgs, ...}: let
    # Relative mouse, or the camera would stop at the edge of the screen.
    # System keys go to the desktop while the stream has the focus.
    # --quit-after gives the desktop its sound output back; the game stays open.
    minecraft = pkgs.writeShellScriptBin "minecraft-desktop" ''
      exec ${pkgs.moonlight-qt}/bin/moonlight stream desktopnixos Minecraft \
        --1080 --fps 60 --bitrate 20000 \
        --display-mode fullscreen \
        --no-absolute-mouse --capture-system-keys always \
        --quit-after "$@"
    '';
  in {
    home.packages = [
      pkgs.moonlight-qt
      minecraft
      (pkgs.makeDesktopItem {
        name = "minecraft-desktop";
        desktopName = "Minecraft (desktop)";
        comment = "Play Minecraft on the desktop, streamed to this machine";
        exec = "minecraft-desktop";
        icon = "moonlight";
        categories = ["Game"];
        keywords = ["mc" "minecraft" "moonlight" "stream"];
      })
    ];
  };

  flake.featureMeta.moonlight = {
    requires = ["desktop" "tailscale"];
    kind = "gui";
    provides.userBins = ["moonlight" "minecraft-desktop"];
  };

  # feature test: there is no host to stream from; check that every flag of the
  # launcher still exists, since an unknown one makes Moonlight exit at once.
  flake.featureTests.moonlight.testScript = ''
    machine.succeed("test -e /etc/profiles/per-user/tester/share/applications/minecraft-desktop.desktop")
    known = machine.succeed("su - tester -c 'QT_QPA_PLATFORM=offscreen moonlight stream --help 2>&1'")
    script = machine.succeed("cat $(readlink -f /etc/profiles/per-user/tester/bin/minecraft-desktop)")
    for flag in [word for word in script.split() if word.startswith("--")]:
        assert flag in known, f"moonlight does not know {flag}"
  '';
}
