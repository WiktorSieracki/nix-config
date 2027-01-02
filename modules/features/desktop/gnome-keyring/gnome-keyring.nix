# The login keyring (niri enables its service) with an upstream crash fixed.
# Not a feature: it only replaces a package. Why and until when: notes.md.
{inputs, ...}: {
  flake.overlays.gnome-keyring = _final: prev: {
    gnome-keyring = prev.gnome-keyring.overrideAttrs (old: {
      patches = (old.patches or []) ++ [./opensession.patch];
    });
    # Needs a keyring only for its own tests. With the patched one it is no
    # longer in nixpkgs' cache, and compiles for a long time (nodejs included).
    bitwarden-desktop = prev.bitwarden-desktop.override {inherit (prev) gnome-keyring;};
  };

  flake.cachePackages.gnome-keyring = pkgs: pkgs.gnome-keyring;

  perSystem = {
    pkgs,
    system,
    ...
  }: let
    # Thousands of clients that connect and ask for a session at once. Without
    # the patch the daemon aborts within a second.
    raceTest = gnome-keyring:
      pkgs.runCommandCC "gnome-keyring-opensession" {
        nativeBuildInputs = [pkgs.pkg-config pkgs.dbus];
        buildInputs = [pkgs.glib];
      } ''
        cc -O2 -Wall -o race ${./opensession-race.c} $(pkg-config --cflags --libs gio-2.0)

        export HOME=$PWD/home XDG_RUNTIME_DIR=$PWD/run
        mkdir -p -m 700 "$HOME" "$XDG_RUNTIME_DIR"
        # No <servicedir>: the bus must not start a second daemon after a crash.
        cat > bus.conf <<EOF
        <busconfig>
          <type>session</type>
          <listen>unix:path=$PWD/bus</listen>
          <auth>EXTERNAL</auth>
          <policy context="default">
            <allow send_destination="*" eavesdrop="true"/>
            <allow eavesdrop="true"/>
            <allow own="*"/>
          </policy>
        </busconfig>
        EOF
        dbus-daemon --config-file=bus.conf --nofork &
        export DBUS_SESSION_BUS_ADDRESS=unix:path=$PWD/bus
        for _ in $(seq 100); do [ -S bus ] && break; sleep 0.1; done

        ${gnome-keyring}/bin/gnome-keyring-daemon --foreground --components=secrets > daemon.log 2>&1 &
        daemon=$!
        up=
        for _ in $(seq 100); do
          if dbus-send --session --print-reply --dest=org.freedesktop.DBus / \
            org.freedesktop.DBus.NameHasOwner string:org.freedesktop.secrets | grep -q true; then
            up=1
            break
          fi
          sleep 0.1
        done
        [ -n "$up" ] || { cat daemon.log; echo "the daemon did not start"; exit 1; }

        ok=1
        timeout 60 ./race 16 200 || ok=
        kill -0 "$daemon" || { echo "the daemon died"; ok=; }
        [ -n "$ok" ] || { tail -20 daemon.log; exit 1; }
        touch $out
      '';
  in {
    checks.gnome-keyring-opensession = raceTest pkgs.gnome-keyring;
    # The same test on the package as nixpkgs has it. Once this one passes,
    # upstream has the fix and the overlay can go.
    legacyPackages.gnome-keyring-opensession-unpatched =
      raceTest inputs.nixpkgs.legacyPackages.${system}.gnome-keyring;
  };
}
