let
  # The same Parakeet as the ONNX model Handy 0.10 dropped, in the format that
  # runs on the GPU. Url and hash are Handy's own catalog entry for it
  # (src-tauri/src/catalog/catalog.json); see notes.md before changing them.
  modelRepo = "handy-computer/parakeet-tdt-0.6b-v3-gguf";
  modelFile = "parakeet-tdt-0.6b-v3-Q8_0.gguf";
  modelPath = "com.pais.handy/models/${modelFile}";

  # Without this switch of ggml's Vulkan backend, a card filled by a game or
  # ollama fails every dictation with "out of memory"; with it, what does not
  # fit goes to RAM. A wrapper, so nixpkgs' build of Handy is still used.
  mkHandy = pkgs:
    pkgs.symlinkJoin {
      inherit (pkgs.handy) name meta;
      paths = [pkgs.handy];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        rm $out/bin/handy
        makeWrapper ${pkgs.handy}/bin/handy $out/bin/handy --set-default GGML_VK_ALLOW_SYSMEM_FALLBACK 1
      '';
    };

  # The settings file is Handy's, not ours: change one value, once, and only
  # when it names the model this Handy can no longer load. Anything else the
  # user picked stays.
  mkModelMigration = pkgs:
    pkgs.writeShellApplication {
      name = "handy-model-migration";
      runtimeInputs = [pkgs.coreutils pkgs.jq pkgs.procps];
      text = ''
        data=''${XDG_DATA_HOME:-$HOME/.local/share}
        settings=$data/com.pais.handy/settings_store.json

        # Without the new model the old selection is better: Handy then offers
        # the download itself.
        [ -s "$data/${modelPath}" ] || exit 0
        # No settings (new user), broken JSON, another model: not our business.
        [ -f "$settings" ] && [ ! -L "$settings" ] || exit 0
        selected=$(jq -r '.settings.selected_model' "$settings" 2>/dev/null) || exit 0
        [ "$selected" = parakeet-tdt-0.6b-v3 ] || exit 0
        # A running Handy would write its own copy back over the change.
        ! pgrep -u "$(id -u)" -x .handy-wrapped >/dev/null || exit 0

        new=$(mktemp "$settings.XXXXXX")
        trap 'rm -f "$new"' EXIT
        jq '.settings.selected_model = "${modelRepo}/${modelFile}"' "$settings" >"$new"
        chmod --reference="$settings" "$new"
        cp -p "$settings" "$settings.before-gguf"
        mv "$new" "$settings"
      '';
    };

  # Push-to-talk for `Mod+V`: `handy --toggle-transcription` forwards the toggle
  # to the running instance. Doing that from a bare bind fails two ways --
  # with no instance running the flag starts a whole app inside niri's
  # transient scope (which dies with the bind), and a toggle sent while handy
  # is still starting is dropped ("TranscriptionCoordinator not initialized").
  # See notes.md.
  mkHandyToggle = pkgs:
    pkgs.writeShellApplication {
      name = "handy-toggle";
      runtimeInputs = [pkgs.gawk pkgs.coreutils pkgs.libnotify pkgs.systemd];
      text = ''
        handy=${mkHandy pkgs}/bin/handy

        # True once handy.service's main process has installed its SIGUSR2
        # handler, which handy does right after initializing the coordinator
        # that toggles act on -- so it doubles as "ready for a toggle". SigCgt
        # is a 64-bit hex mask of caught signals; bit 11 (0-indexed) is signal
        # 12, SIGUSR2. The PID comes from the unit, not pgrep: nixpkgs' wrapper
        # names the process `.handy-wrapped`.
        ready() {
          local pid sigcgt
          pid=$(systemctl --user show --property=MainPID --value handy.service 2>/dev/null || true)
          [ -n "$pid" ] && [ "$pid" != 0 ] || return 1
          sigcgt=$(awk '/^SigCgt:/{print $2}' "/proc/$pid/status" 2>/dev/null || true)
          [ -n "$sigcgt" ] && ((0x$sigcgt & (1 << 11)))
        }

        if ! ready; then
          # niri runs every bind inside a transient app-niri-*.scope and tears
          # that scope down the moment the bound command exits -- which would
          # take a backgrounded handy down with it. Give handy its own user unit
          # so it outlives this script. niri sets the display variables for the
          # processes it spawns, so forward them rather than trusting whatever
          # the user manager happened to import. An already active unit is one
          # still starting up: just wait for it. No `--no-tray`: since 0.9 handy
          # ignores `--start-hidden` without a tray icon and opens its window.
          # The old model is gone from Handy 0.10; a failure here must not
          # cost the user the keypress.
          ${mkModelMigration pkgs}/bin/handy-model-migration || true

          if ! systemctl --user is-active --quiet handy.service \
            && ! systemd-run --user --quiet --collect --unit=handy \
              --description="Handy speech-to-text" \
              --setenv=WAYLAND_DISPLAY="''${WAYLAND_DISPLAY:-}" \
              --setenv=DISPLAY="''${DISPLAY:-}" \
              --setenv=XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-}" \
              --setenv=XDG_SESSION_TYPE="''${XDG_SESSION_TYPE:-}" \
              -- "$handy" --start-hidden; then
            notify-send -t 3000 "Handy" "could not start handy.service"
            exit 1
          fi

          # Ready ~1 s after a cold start; 10 s is a generous ceiling. Bound by
          # wall clock, not iteration count: each probe forks systemctl and awk.
          deadline=$(($(date +%s) + 10))
          until ready; do
            if [ "$(date +%s)" -ge "$deadline" ]; then
              notify-send -t 3000 "Handy" "did not become ready within 10 s"
              exit 1
            fi
            sleep 0.05
          done
        fi

        exec "$handy" --toggle-transcription
      '';
    };
in {
  flake.niriBinds.handy = {pkgs, ...}: {
    "Mod+V" = _: {
      props."hotkey-overlay-title" = "Handy: push-to-talk";
      content."spawn" = ["${mkHandyToggle pkgs}/bin/handy-toggle"];
    };
  };

  flake.modules.homeManager.handy = {pkgs, ...}: {
    home.packages = [
      (mkHandy pkgs)
      (mkHandyToggle pkgs)
      pkgs.wtype
    ];
    # `force`: a copy Handy downloaded itself is the same file.
    xdg.dataFile.${modelPath} = {
      force = true;
      source = pkgs.fetchurl {
        url = "https://huggingface.co/${modelRepo}/resolve/85ac09ea12fc4b1112fa76810059364bc6adc9de/${modelFile}";
        hash = "sha256-WFn3eUTvzY6vojpjUHMZYLK1WyID31HzGWZcgH2ALMc=";
        meta.license = pkgs.lib.licenses.cc-by-40;
      };
    };
  };

  flake.featureMeta.handy = {
    requires = ["desktop"];
    kind = "gui";
    # nixpkgs' handy; binary is `handy`, in the HM profile.
    # `handy-toggle` drives it from the niri bind.
    provides.userBins = ["handy" "handy-toggle"];
  };

  # feature test: the binaries come from `provides`; the script checks the model
  # migration, with a stand-in for the 740 MB model.
  flake.featureTests.handy = {
    extraNixosModules = [({pkgs, ...}: {environment.systemPackages = [(mkModelMigration pkgs)];})];
    extraHmModules = [
      ({
        pkgs,
        lib,
        ...
      }: {
        xdg.dataFile.${modelPath}.source = lib.mkForce (pkgs.writeText "stand-in-model" "gguf");
      })
    ];
    testScript = ''
      import json

      data = "/home/tester/.local/share/com.pais.handy"
      settings = f"{data}/settings_store.json"
      old = "parakeet-tdt-0.6b-v3"
      new = "${modelRepo}/${modelFile}"

      def migrate(content):
          """Run the migration on this settings file; return what it left there."""
          machine.succeed(f"rm -f {settings}*")
          if content is not None:
              machine.succeed(f"cat > {settings} <<'EOF'\n{content}\nEOF")
              machine.succeed(f"chown tester: {settings}; chmod 600 {settings}")
          machine.succeed("su - tester -c handy-model-migration")
          return machine.succeed(f"cat {settings} 2>/dev/null || true").strip()

      def store(model):
          return json.dumps({"settings": {"selected_model": model, "volume": 0.5}, "other": [1]})

      with subtest("Handy starts with the switch for a full card, and its ggml still knows it"):
          handy = machine.succeed("su - tester -c 'readlink -f $(command -v handy)'").strip()
          for file in [handy, handy.replace("bin/handy", "lib/Handy/libggml-vulkan.so")]:
              machine.succeed(f"grep -q GGML_VK_ALLOW_SYSMEM_FALLBACK {file}")

      with subtest("the model is where Handy looks for it"):
          machine.succeed(f"su - tester -c 'test -s {data}/models/${modelFile}'")

      with subtest("the dropped model is replaced, everything else kept"):
          assert json.loads(migrate(store(old))) == json.loads(store(new))
          assert machine.succeed(f"cat {settings}.before-gguf").strip() == store(old)
          assert machine.succeed(f"stat -c '%a %U' {settings}").strip() == "600 tester"
          before = machine.succeed(f"stat -c '%i %y' {settings}")
          machine.succeed("su - tester -c handy-model-migration")
          assert machine.succeed(f"stat -c '%i %y' {settings}") == before, "second run wrote again"

      with subtest("any other choice and any broken file stay byte for byte"):
          for content in [store("small"), store(""), store(new), store("parakeet-tdt-0.6b-v2"), "{}", "", '{"settings": {"sel']:
              assert migrate(content) == content, content
              machine.fail(f"test -e {settings}.before-gguf")
          assert migrate(None) == ""
          machine.fail(f"test -e {settings}")

      with subtest("hands off while Handy runs"):
          # A shell under Handy's process name: pgrep must see it, as it sees Handy.
          machine.succeed("cp $(readlink -f /run/current-system/sw/bin/bash) /tmp/.handy-wrapped")
          machine.succeed(
              "systemd-run --unit=fake-handy --uid=tester /tmp/.handy-wrapped"
              " -c 'while /run/current-system/sw/bin/sleep 1; do :; done'"
          )
          machine.wait_until_succeeds("pgrep -u tester -x .handy-wrapped", timeout=30)
          assert migrate(store(old)) == store(old)
          machine.succeed("systemctl stop fake-handy")

      with subtest("no model on disk: leave the choice to Handy"):
          machine.succeed(f"rm {data}/models/${modelFile}")
          assert migrate(store(old)) == store(old)
    '';
  };
}
