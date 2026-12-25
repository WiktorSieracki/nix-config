let
  mkPokexgames = pkgs: let
    # PokeXGames ships one unversioned zip (Windows + Linux client side by side).
    # It is only the bootstrap: on first start the client downloads its own
    # updates into the directory it runs from — see notes.md.
    src = pkgs.fetchurl {
      url = "https://download.pokexgames.com/pxg-linux.zip";
      hash = "sha256-Qi8WnH+tPhOoAFT9knoYhi9YoHG2l6AIb1kjT1jB8yo=";
    };

    icon = pkgs.runCommand "pokexgames-icon" {nativeBuildInputs = [pkgs.unzip];} ''
      unzip -qj ${src} assets/pxgmeclient.png
      install -Dm644 pxgmeclient.png $out/share/pixmaps/pokexgames.png
    '';

    desktopItem = pkgs.makeDesktopItem {
      name = "pokexgames";
      desktopName = "PokeXGames";
      exec = "pokexgames";
      icon = "pokexgames";
      categories = ["Game"];
    };

    # The client patches itself in place, so it can't run from the read-only
    # store: unpack it once into a writable per-user dir and run it from there.
    launcher = pkgs.writeShellScript "pokexgames-launcher" ''
      set -eu
      dir="''${XDG_DATA_HOME:-$HOME/.local/share}/pokexgames"
      if [ ! -e "$dir/pxgme-linux" ]; then
        mkdir -p "$dir"
        ${pkgs.unzip}/bin/unzip -qo ${src} -d "$dir"
        chmod +x "$dir/pxgme-linux"
      fi
      # On its first start the client drops its own launcher entry, which execs
      # the raw binary outside this FHS env and so never starts on NixOS. Shadow
      # it with a hidden stub (the client only writes the file when missing).
      apps="''${XDG_DATA_HOME:-$HOME/.local/share}/applications"
      mkdir -p "$apps"
      printf '[Desktop Entry]\nType=Application\nName=PokeXGames\nHidden=true\nNoDisplay=true\n' \
        > "$apps/pxgme.desktop"

      cd "$dir"
      exec ./pxgme-linux "$@"
    '';

    # A prebuilt glibc binary that only links fontconfig and dlopens the rest
    # (SDL: GL/EGL/Vulkan, X11/Wayland, Pulse/ALSA) from the standard paths —
    # an FHS env serves those without patching the self-updating binary.
    fhs = pkgs.buildFHSEnv {
      name = "pokexgames";
      runScript = launcher;
      # bwrap's --die-with-parent (PR_SET_PDEATHSIG) races niri's double fork:
      # niri's intermediate child lingers until the systemd scope exists, and
      # when it exits after bwrap armed the signal the game is SIGKILLed before
      # it opens a window — clicking the launcher then "sometimes" does nothing.
      # See notes.md (2026-11-20).
      dieWithParent = false;
      targetPkgs = p:
        with p; [
          fontconfig
          freetype
          libGL
          libglvnd
          vulkan-loader
          libx11
          libxext
          libxcursor
          libxfixes
          libxi
          libxrandr
          libxscrnsaver
          libxcb
          libxkbcommon
          wayland
          alsa-lib
          libpulseaudio
          dbus
          udev
        ];
    };

    # The client has ignored SIGTERM at shutdown, which held the machine for
    # systemd's default 90 s. It runs in a user scope of its own with a short
    # stop limit — see notes.md (2026-12-25).
    wrapper = pkgs.writeShellScript "pokexgames" ''
      game=${fhs}/bin/pokexgames
      run=${pkgs.systemd}/bin/systemd-run
      scope=(--user --scope --quiet --collect --expand-environment=no
        --property=TimeoutStopSec=5s
        # Stop at logout too, or a windowless client stays behind. At shutdown
        # After= stops it before the compositor, so it can still save and exit.
        --property=PartOf=graphical-session.target
        --property=After=graphical-session.target)

      # niri moves what it spawns into a scope of its own, and keeps a copy of
      # itself as our parent until that is done. Moving before that would let
      # niri take us back out of our scope.
      argv0=
      read -r -d "" argv0 2>/dev/null </proc/$PPID/cmdline || true
      case $argv0 in
        niri | */niri)
          for _ in {1..100}; do
            read -r _ _ _ parent _ </proc/$$/stat
            [ "$parent" = "$PPID" ] || break
            ${pkgs.coreutils}/bin/sleep 0.01
          done
          ;;
      esac

      # Without a user manager (or if it refuses) the game still has to start.
      if "$run" "''${scope[@]}" -- ${pkgs.coreutils}/bin/true 2>/dev/null; then
        exec "$run" "''${scope[@]}" --unit="app-pokexgames-$$" -- "$game" "$@"
      fi
      exec "$game" "$@"
    '';
  in
    pkgs.runCommand "pokexgames" {meta.mainProgram = "pokexgames";} ''
      install -Dm755 ${wrapper} $out/bin/pokexgames
      install -Dm644 ${desktopItem}/share/applications/pokexgames.desktop \
        $out/share/applications/pokexgames.desktop
      install -Dm644 ${icon}/share/pixmaps/pokexgames.png \
        $out/share/pixmaps/pokexgames.png
    '';
in {
  flake.modules.nixos.pokexgames = {pkgs, ...}: {
    environment.systemPackages = [(mkPokexgames pkgs)];
  };

  flake.featureMeta.pokexgames = {
    requires = ["desktop"];
    kind = "gui";
    provides.systemBins = ["pokexgames"];
  };

  # feature test: a gui feature doesn't open a window in the VM, but the
  # launcher runs headless. Two halves: the bootstrap (no user manager there, so
  # this is also the fallback that starts the client directly), then the stop
  # limit, with a stand-in put where the self-updated client lives.
  flake.featureTests.pokexgames = {
    testScript = ''
      machine.execute("timeout 30 pokexgames")
      machine.succeed("test -x /root/.local/share/pokexgames/pxgme-linux")
      machine.succeed("test -f /root/.local/share/pokexgames/assets/init.klua")
      machine.succeed("grep -qx Hidden=true /root/.local/share/applications/pxgme.desktop")

      machine.succeed("""
        mkdir -p /root/standin/pokexgames
        cat > /root/standin/pokexgames/pxgme-linux <<'EOF'
      #!/bin/sh
      if [ "$1" = exit ]; then
        printf '%s\\n' "$2" "$MARKER" > /root/standin/seen
        exit 7
      fi
      trap "" TERM
      echo $$ > /root/standin/pid
      exec sleep 600
      EOF
        chmod +x /root/standin/pokexgames/pxgme-linux
      """)
      machine.succeed("systemctl start user@0.service")
      user = "XDG_RUNTIME_DIR=/run/user/0 XDG_DATA_HOME=/root/standin"

      # Arguments, environment and exit code pass through, unexpanded.
      status, _ = machine.execute(f"{user} MARKER=kept pokexgames exit '$HOME ''${{x}} %h'")
      assert status == 7, f"exit code {status}"
      machine.succeed("""printf '%s\\n' '$HOME ''${x} %h' kept | diff - /root/standin/seen""")

      # Started twice: each gets a scope of its own with the short stop limit.
      for n in (1, 2):
          machine.succeed(f"{user} pokexgames >/dev/null 2>&1 &")
      ctl = "XDG_RUNTIME_DIR=/run/user/0 systemctl --user"
      machine.wait_until_succeeds(f"test $({ctl} list-units --no-legend 'app-pokexgames-*.scope' | wc -l) = 2", timeout=60)
      machine.wait_until_succeeds("test -s /root/standin/pid", timeout=60)
      scopes = [l.split()[0] for l in machine.succeed(f"{ctl} list-units --plain --no-legend 'app-pokexgames-*.scope'").splitlines()]
      for scope in scopes:
          shown = machine.succeed(f"{ctl} show {scope} -p TimeoutStopUSec -p PartOf")
          assert "TimeoutStopUSec=5s\n" in shown, shown
          assert "PartOf=graphical-session.target\n" in shown, shown
      pid = machine.succeed("cat /root/standin/pid").strip()
      assert "/app-pokexgames-" in machine.succeed(f"cat /proc/{pid}/cgroup")

      # A client that ignores SIGTERM is gone within the limit, not after 90 s.
      import time
      started = time.monotonic()
      machine.succeed(f"{ctl} stop {' '.join(scopes)}", timeout=120)
      took = time.monotonic() - started
      print(f"stopping a client that ignores SIGTERM took {took:.1f} s")
      assert 4 < took < 20, took
      machine.fail(f"test -e /proc/{pid}")
    '';
  };
}
