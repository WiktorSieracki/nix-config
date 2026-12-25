{
  # Logitech G502 HERO: the open-source "G Hub on Linux" setup.
  #
  # The G502's spare buttons are remapped (in onboard memory, via libratbag)
  # to unused function keys, which niri then binds to PipeWire mute scripts:
  #   thumb-back button (index 3) -> F13 -> mic-mute-toggle  (mute)
  #   profile button   (index 8) -> F14 -> deafen-toggle     (deafen)
  # Cursor speed lives in niri.nix (input.mouse.accel-speed).
  flake.modules.nixos.mouse = {pkgs, ...}: let
    micMute = pkgs.writeShellApplication {
      name = "mic-mute-toggle";
      runtimeInputs = [pkgs.wireplumber pkgs.libnotify pkgs.gnugrep];
      text = ''
        wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle
        if wpctl get-volume @DEFAULT_AUDIO_SOURCE@ | grep -q MUTED; then
          notify-send -t 1200 -h string:x-canonical-private-synchronous:micmute "🎙️ Mic muted"
        else
          notify-send -t 1200 -h string:x-canonical-private-synchronous:micmute "🎙️ Mic live"
        fi
      '';
    };

    # "Deafen" = mute only Discord's audio output stream(s), so other apps
    # (Spotify, browser, games) keep playing.
    deafen = pkgs.writeShellApplication {
      name = "deafen-toggle";
      runtimeInputs = [pkgs.wireplumber pkgs.pipewire pkgs.libnotify pkgs.gnugrep pkgs.jq];
      text = ''
        mapfile -t ids < <(
          pw-dump | jq -r '
            .[]
            | select(.type=="PipeWire:Interface:Node")
            | select((.info.props["media.class"] // "")=="Stream/Output/Audio")
            | select(
                ((.info.props["application.name"]              // "") | ascii_downcase | test("discord"))
                or ((.info.props["node.name"]                 // "") | ascii_downcase | test("discord"))
                or ((.info.props["application.process.binary"] // "") | ascii_downcase | test("discord"))
                or ((.info.props["media.name"]                // "") | ascii_downcase | test("discord"))
              )
            | .id'
        )
        if [ "''${#ids[@]}" -eq 0 ]; then
          notify-send -t 1200 -h string:x-canonical-private-synchronous:deafen "🎧 Discord: no audio stream"
          exit 0
        fi
        if wpctl get-volume "''${ids[0]}" | grep -q MUTED; then
          target=0; msg="🔊 Discord undeafened"
        else
          target=1; msg="🔇 Discord deafened"
        fi
        for id in "''${ids[@]}"; do
          wpctl set-mute "$id" "$target"
        done
        notify-send -t 1200 -h string:x-canonical-private-synchronous:deafen "$msg"
      '';
    };

    # HID name of the G502 HERO: bus 3 (USB), vendor 046d, product c08b.
    hidId = "0003:046D:C08B";

    # Re-apply the onboard button remap when the mouse appears. The mapping also
    # persists in the mouse's hardware, but this makes it reproducible (e.g.
    # after a reset or using the mouse on another machine).
    applyButtons = pkgs.writeShellApplication {
      name = "g502-apply-buttons";
      runtimeInputs = [pkgs.libratbag pkgs.gnugrep pkgs.gawk pkgs.coreutils];
      text = ''
        ratbagctl=''${RATBAGCTL:-ratbagctl} # overridden by the feature test
        connected() {
          local devices=(/sys/bus/hid/devices/${hidId}.*)
          [ -e "''${devices[0]}" ]
        }
        # ratbagd may need a moment to list a mouse that was just plugged in.
        dev=""
        for _ in $(seq 1 30); do
          if ! connected; then
            echo "G502 not connected; skipping button remap"
            exit 0
          fi
          dev=$("$ratbagctl" list 2>/dev/null | grep -iF 'G502 HERO' | head -n1 | cut -d: -f1 || true)
          [ -n "$dev" ] && break
          sleep 1
        done
        if [ -z "$dev" ]; then
          echo "G502 connected, but ratbagd does not list it; skipping button remap"
          exit 0
        fi
        # Every committing ratbagctl call makes libratbag rewrite all onboard
        # profiles to flash (~1.5 s), changed or not. So write only when the
        # mouse differs from what we want, and then in a single commit.
        info=$("$ratbagctl" "$dev" info || true)
        profile0=$(awk '/^Profile /{p = /^Profile 0:/} p' <<<"$info")
        configured() {
          # libratbag 0.18 reads the active profile off by one: "1" is profile 0.
          grep -q '^Profile 1: (active)' <<<"$info" || return 1
          local want
          for want in \
            ' 800dpi (active)' \
            'LED: 0, depth: rgb, mode: on,' \
            'LED: 1, depth: rgb, mode: on,' \
            "Button: 7 is mapped to macro '↕KEY_F13'" \
            "Button: 6 is mapped to macro '↕KEY_F14'" \
            'Button: 8 is mapped to none'; do
            grep -qF -- "$want" <<<"$profile0" || return 1
          done
        }
        if configured; then
          echo "G502 already configured; nothing to write"
          exit 0
        fi

        stage() { "$ratbagctl" --nocommit "$dev" "$@"; }
        # Use the clean profile 0 (profile 2 carried junk Ctrl+C/V macros and a
        # broken resolution table). Lock a calm DPI and a solid (non-cycling) LED
        # so the pointer speed and lighting can't drift.
        stage profile 0 dpi set 800
        stage profile 0 led 0 set mode on
        stage profile 0 led 1 set mode on
        # Top-left pair next to the left click (emit KEY_F13/F14 -> XF86Tools/XF86Launch5).
        stage profile 0 button 7 action set key KEY_F13   # -> mute
        stage profile 0 button 6 action set key KEY_F14   # -> deafen
        stage profile 0 button 8 action set disabled      # disable profile-cycle (prevents profile/DPI drift)
        # Last and without --nocommit: this one writes the whole batch.
        "$ratbagctl" "$dev" profile active set 0
      '';
    };
  in {
    # libratbag/ratbagd reprograms the mouse; piper is its GUI editor.
    services.ratbagd.enable = true;

    environment.systemPackages = [
      pkgs.piper
      pkgs.libratbag
      micMute
      deafen
      applyButtons
    ];

    # The mouse starts the unit, at boot and on every plug-in; nothing in the
    # boot waits for it.
    services.udev.extraRules = ''
      SUBSYSTEM=="hidraw", KERNELS=="${hidId}.*", TAG+="systemd", ENV{SYSTEMD_WANTS}+="g502-apply-buttons.service"
    '';

    systemd.services.g502-apply-buttons = {
      description = "Apply G502 onboard button remap (mute/deafen keys)";
      # Active for as long as the mouse is plugged in: a `switch` that changes
      # the script then re-applies it, and unplugging stops the unit, so the
      # next plug-in runs it again.
      unitConfig.StopWhenUnneeded = true;
      # A loose cable must not lock the unit out.
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${applyButtons}/bin/g502-apply-buttons";
      };
    };
  };

  # Remapped mouse keys -> mute scripts (scripts are on PATH via systemPackages).
  # NB: this xkb keymap maps the KEY_F13/KEY_F14 keycodes the mouse emits to the
  # XF86Tools / XF86Launch5 keysyms, so niri must bind *those* (verified via wev).
  flake.niriBinds.mouse = _: {
    "XF86Tools".spawn-sh = "mic-mute-toggle"; # button 7 (KEY_F13) -> mute
    "XF86Launch5".spawn-sh = "deafen-toggle"; # button 6 (KEY_F14) -> deafen
  };

  # No physical G502 in a VM, so what a write does to the mouse is untestable. The
  # test plugs in a virtual one (fake-g502.py) with a fake ratbagctl instead.
  flake.featureMeta.mouse = {
    requires = [];
    kind = "service";
    runtimeUntestable = true;
    provides.systemBins = ["mic-mute-toggle" "deafen-toggle" "g502-apply-buttons"];
  };

  flake.featureTests.mouse = {
    extraNixosModules = [
      ({pkgs, ...}: let
        fakeRatbagctl = pkgs.writeShellScriptBin "fake-ratbagctl" ''
          case "$*" in
            list) [ -e /tmp/not-listed ] || echo "fake-mouse:       Logitech G502 HERO Gaming Mouse" ;;
            *" info") cat "$FAKE_INFO" ;;
            *) echo "$*" >> /tmp/ratbag.log ;;
          esac
        '';
      in {
        # `ratbagctl info` of a correctly configured G502 HERO (libratbag 0.18).
        environment.etc."g502-info".source = ./g502-info.txt;
        environment.systemPackages = [
          fakeRatbagctl
          (pkgs.writeShellScriptBin "fake-g502" "exec ${pkgs.python3}/bin/python3 ${./fake-g502.py}")
        ];
        boot.kernelModules = ["uhid"];
        # The mouse the unit sees always differs from what we want, so every run
        # of the unit leaves its writes in /tmp/ratbag.log.
        systemd.services.g502-apply-buttons.environment = {
          RATBAGCTL = "${fakeRatbagctl}/bin/fake-ratbagctl";
          FAKE_INFO = "/dev/null";
        };
        # A later generation in which the unit changed.
        specialisation.changed.configuration.systemd.services.g502-apply-buttons.environment.CHANGED = "1";
      })
    ];
    testScript = ''
      # ratbagd is dbus-activated and has no physical device to bind to here, so
      # it can't be waited on — but the unit must be installed.
      machine.succeed("systemctl cat ratbagd.service")

      UNIT = "g502-apply-buttons.service"

      def plug():
          machine.succeed("systemd-run --collect --unit=fake-g502 fake-g502")

      def unplug():
          machine.succeed("systemctl stop fake-g502")
          machine.wait_until_succeeds(f"systemctl show -p ActiveState {UNIT} | grep -x ActiveState=inactive")

      def expect_applied(why):
          machine.wait_for_unit(UNIT)
          calls = machine.succeed("cat /tmp/ratbag.log; rm /tmp/ratbag.log").splitlines()
          assert len(calls) == 7, f"{why}: expected one run of the unit, got {calls}"

      # Without the mouse the boot must neither run the unit nor wait for it.
      machine.fail(f"systemctl list-dependencies --plain multi-user.target | grep {UNIT}")
      machine.succeed(f"systemctl show -p ExecMainStartTimestampMonotonic {UNIT} | grep -x '.*=0'")
      machine.succeed("timeout 5 g502-apply-buttons | grep 'not connected'")

      # Every plug-in runs it once, and it stays active while the mouse is there.
      for _ in range(2):
          plug()
          expect_applied("plug-in")
          machine.succeed("systemctl daemon-reload")
          machine.succeed("udevadm trigger --settle")
          machine.succeed("test ! -e /tmp/ratbag.log")
          unplug()

      # ratbagd that lists the mouse late, and a mouse that leaves meanwhile.
      machine.succeed("touch /tmp/not-listed")
      plug()
      machine.wait_until_succeeds(f"systemctl show -p ActiveState {UNIT} | grep -x ActiveState=activating")
      unplug()
      machine.succeed(f"systemctl show -p Result {UNIT} | grep -x Result=success")
      plug()
      machine.wait_until_succeeds(f"systemctl show -p ActiveState {UNIT} | grep -x ActiveState=activating")
      machine.succeed("rm /tmp/not-listed")
      expect_applied("late ratbagd")

      # g502-apply-buttons against a fake ratbagctl: every call that commits
      # rewrites the mouse's flash (~1.5 s each), so a configured mouse must get
      # none and a drifted one exactly one, at the end of the batch.
      def commits(info):
          machine.succeed("rm -f /tmp/ratbag.log; touch /tmp/ratbag.log")
          machine.succeed(f"FAKE_INFO={info} RATBAGCTL=fake-ratbagctl g502-apply-buttons")
          calls = machine.succeed("cat /tmp/ratbag.log; rm /tmp/ratbag.log").splitlines()
          return calls, [c for c in calls if not c.startswith("--nocommit")]

      calls, _ = commits("/etc/g502-info")
      assert calls == [], f"configured mouse was written to: {calls}"

      for drift in [
          "s/macro '↕KEY_F13'/'resolution-up'/",
          "s/800dpi (active)/800dpi/",
          "s/^Profile 1: (active)/Profile 1:/",
          "s/LED: 1, depth: rgb, mode: on/LED: 1, depth: rgb, mode: cycle/",
      ]:
          machine.succeed(f"sed \"{drift}\" /etc/g502-info > /tmp/drifted")
          machine.fail("cmp -s /etc/g502-info /tmp/drifted")
          calls, committing = commits("/tmp/drifted")
          assert len(calls) == 7, f"{drift}: {calls}"
          assert committing == [calls[-1]], f"{drift}: expected one final commit, got {committing}"

      # A switch that changes the unit re-applies it to a plugged-in mouse.
      machine.succeed("/run/current-system/specialisation/changed/bin/switch-to-configuration test")
      expect_applied("switch")
      unplug()
    '';
  };
}
