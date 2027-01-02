{
  # Logitech G502 HERO: the open-source "G Hub on Linux" setup.
  #
  # The G502's spare buttons are remapped (in onboard memory, via libratbag)
  # to unused function keys, which niri then binds to PipeWire mute scripts:
  #   thumb-back button (index 3) -> F13 -> mic-mute-toggle  (mute, Discord only)
  #   profile button   (index 8) -> F14 -> deafen-toggle     (deafen, Discord only)
  # Cursor speed lives in niri.nix (input.mouse.accel-speed).
  flake.modules.nixos.mouse = {pkgs, ...}: let
    # What the mute button and the guard share. The file says what the user wants;
    # no file means live.
    discordMic = ''
      wanted_file="''${XDG_STATE_HOME:-$HOME/.local/state}/discord-mic/muted"
      wanted() { if [ -e "$wanted_file" ]; then echo true; else echo false; fi; }

      # pw-dump on stdin -> "<node id> <is it muted>" per microphone stream of
      # Discord. "discord_capture" is the sound of a screen it shares.
      discord_mics() {
        jq --unbuffered -r '
          .[]
          | select(.type == "PipeWire:Interface:Node")
          | (.info.props // {}) as $p
          | select($p["media.class"] == "Stream/Input/Audio")
          | select($p["application.name"] != "discord_capture")
          | select(
              [$p["application.name"], $p["node.name"], $p["application.process.binary"]]
              | any(. // "" | ascii_downcase | contains("discord"))
            )
          | "\(.id) \(.info.params.Props[0].mute)"'
      }

      # Mute or unmute what differs from the wanted state. A stream that is gone
      # by now is no error.
      enforce() {
        local id muted want
        while read -r id muted; do
          want=$(wanted)
          [ "$muted" = "$want" ] && continue
          if [ "$want" = true ]; then want=1; else want=0; fi
          wpctl set-mute "$id" "$want" || true
        done
      }
    '';

    # "Mute" = mute only what Discord records, so the voice assistant and other
    # apps still hear the user.
    micMute = pkgs.writeShellApplication {
      name = "mic-mute-toggle";
      runtimeInputs = [pkgs.wireplumber pkgs.pipewire pkgs.libnotify pkgs.gnugrep pkgs.jq pkgs.coreutils];
      text = ''
        ${discordMic}
        notify() {
          # NOTIFY_SEND: overridden by the feature test
          "''${NOTIFY_SEND:-notify-send}" -t 2000 -h string:x-canonical-private-synchronous:micmute "$1"
        }

        if [ "$(wanted)" = true ]; then
          rm "$wanted_file"
        else
          mkdir -p "$(dirname "$wanted_file")"
          touch "$wanted_file"
        fi
        want=$(wanted)

        # Say what PipeWire reports afterwards, not what was asked of it.
        for _ in 1 2 3 4 5; do
          if ! mics=$(pw-dump | discord_mics); then
            notify "⚠️ PipeWire does not answer: unknown whether Discord can hear you"
            exit 1
          fi
          differ=$(grep -v " $want\$" <<<"$mics" | grep . || true)
          [ -n "$differ" ] || break
          enforce <<<"$differ"
          sleep 0.05
        done

        if [ "$want" = true ]; then
          if [ -n "$differ" ]; then
            notify "⚠️ Muting failed: Discord can still hear you"
            exit 1
          elif [ -n "$mics" ]; then
            notify "🔇 Discord can't hear you"
          else
            notify "🔇 Not in a call. Discord won't hear you in the next one"
          fi
        elif [ -n "$differ" ]; then
          notify "⚠️ Unmuting failed: Discord still can't hear you"
          exit 1
        elif wpctl get-volume @DEFAULT_AUDIO_SOURCE@ | grep -q MUTED; then
          notify "⚠️ Discord is unmuted, but the microphone itself is muted"
        elif [ -n "$mics" ]; then
          notify "🎙️ Discord can hear you"
        else
          notify "🎙️ Not in a call. Discord will hear you in the next one"
        fi
      '';
    };

    # Discord records through a new stream after every change of channel. This
    # keeps each of them as the button left it.
    discordMicGuard = pkgs.writeShellApplication {
      name = "discord-mic-guard";
      runtimeInputs = [pkgs.wireplumber pkgs.pipewire pkgs.jq];
      text = ''
        ${discordMic}
        pw-dump --monitor | discord_mics | enforce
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
        # The kernel numbers every plug-in anew: 0003:046D:C08B.0001, .0003, ...
        mouse() {
          local devices=(/sys/bus/hid/devices/${hidId}.*)
          [ ! -e "''${devices[0]}" ] || echo "''${devices[0]}"
        }
        plugged=$(mouse)
        if [ -z "$plugged" ]; then
          echo "G502 not connected; skipping button remap"
          exit 0
        fi
        # systemd starts no second run while this one lasts, so a mouse that left
        # and came back meanwhile is ours to do. One that only left is no error.
        finish() {
          local code=$? now
          now=$(mouse)
          [ -n "$now" ] || exit 0
          [ "$now" = "$plugged" ] || exec "$0"
          exit "$code"
        }
        trap finish EXIT

        # ratbagd answers after it has probed the mouse (~0.5 s), but one that
        # already runs may hear of a new mouse later than we do.
        dev=""
        for _ in $(seq 1 5); do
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

    # Lives and restarts with PipeWire, like WirePlumber does.
    systemd.user.services.discord-mic-guard = {
      description = "Keep Discord's microphone as the mute button left it";
      wantedBy = ["pipewire.service"];
      bindsTo = ["pipewire.service"];
      after = ["pipewire.service"];
      startLimitIntervalSec = 0;
      serviceConfig = {
        ExecStart = "${discordMicGuard}/bin/discord-mic-guard";
        Restart = "always";
        RestartSec = 1;
      };
    };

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
        # A ratbagd that hangs must not hold up a `switch`.
        TimeoutStartSec = 30;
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
    provides = {
      systemBins = ["mic-mute-toggle" "deafen-toggle" "g502-apply-buttons"];
      userUnits = ["discord-mic-guard.service"];
    };
  };

  flake.featureTests.mouse = {
    extraNixosModules = [
      ({pkgs, ...}: let
        fakeRatbagctl = pkgs.writeShellScriptBin "fake-ratbagctl" ''
          case "$*" in
            list) [ -e /tmp/not-listed ] || echo "fake-mouse:       Logitech G502 HERO Gaming Mouse" ;;
            # /tmp/hold keeps a run here; /tmp/broken fails the next write.
            *" info") while [ -e /tmp/hold ]; do sleep 0.1; done; cat "$FAKE_INFO" ;;
            *) ! rm /tmp/broken 2>/dev/null || exit 1; echo "$*" >> /tmp/ratbag.log ;;
          esac
        '';
      in {
        # `ratbagctl info` of a correctly configured G502 HERO (libratbag 0.18).
        environment.etc."g502-info".source = ./g502-info.txt;
        environment.systemPackages = [
          fakeRatbagctl
          pkgs.pulseaudio # parec
          (pkgs.writeShellScriptBin "fake-notify-send" ''echo "''${!#}" > /tmp/notification'')
          (pkgs.writeShellScriptBin "fake-g502" "exec ${pkgs.python3}/bin/python3 ${./fake-g502.py}")
        ];
        boot.kernelModules = ["uhid"];
        # Sound for the mute button, with a microphone that only hears silence.
        services.pipewire = {
          enable = true;
          pulse.enable = true;
          extraConfig.pipewire."50-test-mic"."context.objects" = [
            {
              factory = "adapter";
              args = {
                "factory.name" = "support.null-audio-sink";
                "node.name" = "test-mic";
                "media.class" = "Audio/Source/Virtual";
                "audio.position" = "MONO";
              };
            }
          ];
        };
        # The socket would start it too, but only once something connects.
        systemd.user.services.pipewire.wantedBy = ["default.target"];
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
      import json
      import shlex
      import time
      from datetime import timedelta

      # ratbagd is dbus-activated and has no physical device to bind to here, so
      # it can't be waited on — but the unit must be installed.
      machine.succeed("systemctl cat ratbagd.service")

      UNIT = "g502-apply-buttons.service"

      def plug():
          machine.succeed("systemd-run --collect --unit=fake-g502 fake-g502")
          machine.wait_until_succeeds("test $(ls /sys/bus/hid/devices | grep -c C08B) = 2")
          machine.succeed("udevadm settle")

      def unplug():
          machine.succeed("systemctl stop fake-g502")
          wait_for("inactive")

      def wait_for(state):
          machine.wait_until_succeeds(f"systemctl show -p ActiveState {UNIT} | grep -x ActiveState={state}", timeout=timedelta(minutes=1))

      def expect_applied(why):
          wait_for("active")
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

      # Unplugged in the middle of a run that then fails: not a failed unit.
      machine.succeed("touch /tmp/hold /tmp/broken")
      plug()
      wait_for("activating")
      machine.succeed("systemctl stop fake-g502; rm /tmp/hold")
      wait_for("inactive")
      machine.succeed(f"systemctl show -p Result {UNIT} | grep -x Result=success")

      # The same, but plugged in again before the run fails: no plug-in is lost.
      machine.succeed("touch /tmp/hold /tmp/broken")
      plug()
      wait_for("activating")
      machine.succeed("systemctl stop fake-g502")
      plug()
      wait_for("activating")
      machine.succeed("rm /tmp/hold")
      expect_applied("re-plug during a run")
      unplug()

      # A failure with the mouse still there is a real one.
      machine.succeed("touch /tmp/broken")
      plug()
      wait_for("failed")
      machine.succeed("systemctl stop fake-g502")

      # ratbagd that lists the mouse late.
      machine.succeed("touch /tmp/not-listed")
      plug()
      wait_for("activating")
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

      # ── the mute button: Discord's microphone only ──
      def tester(command):
          env = "XDG_RUNTIME_DIR=/run/user/$(id -u) NOTIFY_SEND=fake-notify-send"
          return machine.succeed("su - tester -c " + shlex.quote(f"export {env}; {command}"))

      def record(unit, app, binary):
          """Record the way Discord does: through the PulseAudio protocol."""
          tester(
              f"systemd-run --user --collect --unit={unit} parec --client-name={shlex.quote(app)}"
              f" --property=application.process.binary={binary} /dev/null"
          )

      def join_call():
          record("call", "WEBRTC VoiceEngine", ".Discord-wrapped")

      def leave_call():
          tester("systemctl --user stop call")
          expect_mutes({"WEBRTC VoiceEngine": None})

      def mutes():
          """Every source and recording stream by name: is it muted?"""
          found = {}
          for node in json.loads(tester("pw-dump")):
              info = node.get("info") or {}
              props = info.get("props") or {}
              if props.get("media.class") in ["Stream/Input/Audio", "Audio/Source/Virtual"]:
                  name = props.get("application.name") or props["node.name"]
                  found[name] = info["params"]["Props"][0]["mute"]
          return found

      def expect_mutes(expected):
          for _ in range(20):
              now = mutes()
              if all(now.get(name) == muted for name, muted in expected.items()):
                  break
              time.sleep(0.5)
          else:
              raise Exception(f"expected {expected}, got {now}")
          # ...and it has to stay so: WirePlumber restores the last mute of a
          # stream by itself, maybe after the guard has looked.
          time.sleep(2)
          now = mutes()
          assert all(now.get(name) == muted for name, muted in expected.items()), f"expected {expected}, later {now}"

      def press(notification):
          tester("mic-mute-toggle")
          shown = machine.succeed("cat /tmp/notification; rm /tmp/notification").strip()
          assert notification in shown, f"expected '{notification}', got '{shown}'"

      HEARS = "Discord can hear you"
      DEAF = "Discord can't hear you"
      others = {"test-mic": False, "assistant": False, "discord_capture": False}

      tester("systemctl --user start pipewire-pulse.socket wireplumber.service")
      record("assistant", "assistant", "python3")
      # Discord's second recording stream: the sound of a shared screen.
      record("share", "discord_capture", ".Discord-wrapped")
      join_call()
      expect_mutes(others | {"WEBRTC VoiceEngine": False})

      press(DEAF)
      expect_mutes(others | {"WEBRTC VoiceEngine": True})

      # A new channel is a new stream.
      leave_call()
      join_call()
      expect_mutes(others | {"WEBRTC VoiceEngine": True})

      press(HEARS)
      expect_mutes(others | {"WEBRTC VoiceEngine": False})

      # Pressed outside a call it counts for the next one. WirePlumber remembers
      # the opposite from the last call, so only the guard can get this right.
      leave_call()
      press("Discord won't hear you")
      join_call()
      expect_mutes(others | {"WEBRTC VoiceEngine": True})
      leave_call()
      press("Discord will hear you")
      join_call()
      expect_mutes(others | {"WEBRTC VoiceEngine": False})

      # The guard comes back with PipeWire.
      press(DEAF)
      tester("systemctl --user stop call assistant share")
      tester("systemctl --user restart pipewire.service")
      machine.wait_for_unit("discord-mic-guard.service", "tester")
      tester("systemctl --user start wireplumber.service")
      join_call()
      expect_mutes({"test-mic": False, "WEBRTC VoiceEngine": True})

      # Unmuted in Discord is not heard while the microphone itself is muted.
      tester("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ 1")
      press("the microphone itself is muted")
      tester("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ 0")
    '';
  };
}
