{lib, ...}: let
  release = "https://github.com/k2-fsa/sherpa-onnx/releases/download";

  # What the service reads: parakeet/ (speech to text), silero_vad.onnx (is
  # anybody speaking) and voice.onnx (text to speech). See notes.md before
  # changing one of them.
  mkModels = pkgs: let
    unpacked = name: hash:
      pkgs.fetchzip {
        url = "${release}/${name}.tar.bz2";
        inherit hash;
      };
    voice = unpacked "tts-models/vits-piper-pl_PL-meski_wg_glos-medium" "sha256-IDsB/RVu0c6sZomiZlXWiPbFymhEKkPKVe7TRiOMFCo=";
  in
    pkgs.linkFarm "voice-models" {
      parakeet = unpacked "asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8" "sha256-uQ/Udq2GbyYId7Kkbh4bk2uPrFXQq7zoHMxxWs2+bZU=";
      "silero_vad.onnx" = pkgs.fetchurl {
        url = "${release}/asr-models/silero_vad.onnx";
        hash = "sha256-niRJ4Qh0ltjUyrqQfyPgvT942R+lUkebucI6wJy7H9Y=";
      };
      "voice.onnx" = "${voice}/pl_PL-meski_wg_glos-medium.onnx";
      "voice.onnx.json" = "${voice}/pl_PL-meski_wg_glos-medium.onnx.json";
    };

  mkPython = pkgs: pkgs.python3.withPackages (p: [p.claude-agent-sdk p.dbus-fast p.numpy p.onnxruntime p.pathvalidate p.sherpa-onnx]);
  # Piper is packaged as a program only. Its module is taken from there, because
  # turning it into a library would compile it again.
  piperPath = pkgs: "${pkgs.piper-tts}/${pkgs.python3.sitePackages}";

  source = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.fileFilter (file: file.hasExt "py" || file.hasExt "qml") ./voice;
  };

  tests = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.intersection (lib.fileset.unions [./voice ./tests]) (lib.fileset.fileFilter (file: file.hasExt "py" || file.hasExt "qml") ./.);
  };

  mkVoice = pkgs:
    pkgs.writeShellApplication {
      name = "voice";
      runtimeInputs = [pkgs.pipewire pkgs.grim pkgs.wtype pkgs.quickshell];
      runtimeEnv = {
        PYTHONPATH = "${source}:${piperPath pkgs}";
        PYTHONDONTWRITEBYTECODE = "1";
        VOICE_MODELS = "${mkModels pkgs}";
      };
      text = ''exec ${mkPython pkgs}/bin/python3 -m voice "$@"'';
    };

  # Runs a test of tests/ inside a sway that shows nowhere.
  inSway = pkgs: {
    name,
    script,
    config,
    outputs ? 1,
    tools ? [],
    start ? "",
    prepare ? "",
  }:
    pkgs.runCommand name {
      nativeBuildInputs = [(mkPython pkgs) pkgs.sway-unwrapped pkgs.wev pkgs.wtype] ++ tools;
      config = pkgs.writeText "sway.conf" ''
        ${config}
        default_border none
        exec python3 ${tests}/tests/${script} > /build/result 2>&1
      '';
      # wev labels its window in a font of the system.
      FONTCONFIG_FILE = pkgs.makeFontsConf {fontDirectories = [];};
      XDG_DATA_DIRS = "${pkgs.at-spi2-core}/share";
    } ''
      export HOME=$PWD PYTHONPATH=${tests} XDG_RUNTIME_DIR=/build/run
      mkdir -m 700 $XDG_RUNTIME_DIR
      ${prepare}
      WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=${toString outputs} WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
        timeout 120 ${start} sway -c $config > sway.log 2>&1 || true
      cat /build/result || cat sway.log
      mkdir $out
      cp $XDG_RUNTIME_DIR/pictures/* $out/ 2> /dev/null || true
      test -e $XDG_RUNTIME_DIR/passed || exit 1
    '';

  # The program that windows_in_sway.py uses.
  mkForm = pkgs:
    pkgs.stdenvNoCC.mkDerivation {
      name = "form";
      nativeBuildInputs = [pkgs.wrapGAppsHook3 pkgs.gobject-introspection];
      buildInputs = [pkgs.gtk3 (pkgs.python3.withPackages (p: [p.pygobject3]))];
      dontUnpack = true;
      installPhase = ''
        mkdir -p $out/bin
        { echo "#!/usr/bin/env python3"; cat ${./tests/form_in_gtk.py}; } > $out/bin/form
        chmod +x $out/bin/form
      '';
    };

  # The widget in noctalia's bar; its slot is `plugin:voice` in noctalia.nix.
  mkBarPlugin = pkgs:
    pkgs.runCommand "noctalia-plugin-voice" {nativeBuildInputs = [pkgs.qt6.qtdeclarative];} ''
      cd ${./noctalia-plugin}
      # A file that does not parse would silently vanish from the bar.
      for f in *.qml; do qmlformat "$f" > /dev/null; done
      mkdir $out
      cp manifest.json *.qml $out/
    '';
in {
  flake.menuEntries.voice = {
    pkgs,
    lib,
  }: [
    {
      group = "Agent";
      label = "Turn \"hej Claude\" on or off";
      command = ''${lib.getExe pkgs.libnotify} "Hej Claude" "$(voice toggle 2>&1)"'';
    }
  ];

  # The bus through which it uses open windows without the mouse.
  flake.modules.nixos.voice.services.gnome.at-spi2-core.enable = true;

  flake.modules.homeManager.voice = {
    pkgs,
    lib,
    config,
    ...
  }: {
    home.packages = [(mkVoice pkgs)];

    # File by file, so that noctalia can keep a settings.json beside them.
    xdg.configFile."noctalia/plugins/voice" = {
      source = mkBarPlugin pkgs;
      recursive = true;
    };

    # noctalia loads only plugins flagged enabled in its runtime plugins.json.
    home.activation.enableVoiceNoctaliaPlugin = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.xdg.configHome}/noctalia/plugins.json"
      run mkdir -p "$(dirname "$f")"
      [ -s "$f" ] || run ${pkgs.coreutils}/bin/cp ${pkgs.writeText "plugins.json" ''{"version":2,"states":{},"sources":[]}''} "$f"
      run ${pkgs.coreutils}/bin/chmod u+w "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp)
      ${lib.getExe pkgs.jq} '.states.voice = ((.states.voice // {}) + {enabled: true})' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';

    systemd.user.services.voice = {
      Unit = {
        Description = "Talk to Claude Code with \"hej Claude\"";
        After = ["pipewire.service" "wireplumber.service"];
      };
      Install.WantedBy = ["default.target"];
      Service = {
        ExecStart = "${lib.getExe (mkVoice pkgs)} serve";
        # Claude Code and what it runs come from the user's own profile.
        Environment = "PATH=/run/wrappers/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin";
        # A core dump would put the last half minute of sound on the disk.
        LimitCORE = 0;
        Restart = "always";
        RestartSec = 5;
      };
    };
  };

  flake.featureMeta.voice = {
    requires = ["desktop" "claude-code"];
    kind = "service";
    provides = {
      userBins = ["voice"];
      userUnits = ["voice.service"];
      userFiles = [
        "~/.config/noctalia/plugins/voice/manifest.json"
        "~/.config/noctalia/plugins/voice/Main.qml"
      ];
    };
  };

  # feature test: the machine has no microphone, like one whose headset is off.
  # What is heard and said is covered by the unit tests below.
  flake.featureTests.voice = {
    # The models need more than the 1 GiB of a test machine.
    extraNixosModules = [
      ({pkgs, ...}: {
        virtualisation.memorySize = 3072;
        virtualisation.cores = 2;
        environment.systemPackages = [pkgs.python3];
        environment.etc."panel.py".source = ./tests/panel.py;
      })
    ];
    testScript = ''
      def voice(word):
          return machine.succeed(f"su - tester -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) voice {word}'").strip()

      machine.wait_until_succeeds("su - tester -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) voice status'", timeout=120)
      assert voice("status") == "waiting"
      assert voice("off") == "off"
      assert voice("toggle") == "waiting"
      machine.sleep(5)
      restarts = machine.succeed("su - tester -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user show -P NRestarts voice'")
      assert restarts.strip() == "0", restarts

      # One conversation from one start of the computer to the next.
      def history(send=""):
          machine.wait_until_succeeds("su - tester -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) voice status'", timeout=120)
          return machine.succeed(f"python3 /etc/panel.py /run/user/$(id -u tester)/voice.sock {send}")

      assert history() == ""
      assert "przed" in history("przed")
      machine.succeed("su - tester -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user restart voice'")
      assert "przed" in history(), "a restart of the service lost the history"
      machine.shutdown()
      machine.start()
      machine.wait_for_unit("multi-user.target")
      assert history() == "", "the history is still there after a restart of the computer"
      assert "po" in history("po")
    '';
  };

  # With the real models: a changed model or library that no longer hears "stop"
  # fails here.
  perSystem = {
    pkgs,
    self',
    ...
  }: {
    checks.voice-unit = pkgs.runCommand "voice-unit" {nativeBuildInputs = [(mkPython pkgs)];} ''
      export HOME=$PWD PYTHONPATH=${tests}:${piperPath pkgs} VOICE_MODELS=${mkModels pkgs}
      python3 -m unittest discover -s ${tests}/tests -t ${tests} -v 2>&1 | tee $out
    '';

    # Clicks, scrolls and types on two monitors, in a sway that shows nowhere.
    checks.voice-hands = inSway pkgs {
      name = "voice-hands";
      outputs = 2;
      script = "hands_in_sway.py";
      config = ''
        output HEADLESS-1 resolution 1920x1080 position 0 0 scale 1.5
        output HEADLESS-2 resolution 1920x1080 position 1280 100 transform 90
      '';
    };

    # Draws over a window that keeps the focus and gets the clicks.
    checks.voice-drawing = inSway pkgs {
      name = "voice-drawing";
      outputs = 2;
      script = "drawing_in_sway.py";
      config = ''
        output HEADLESS-1 resolution 1920x1080 position 0 0 scale 1.5
        output HEADLESS-2 resolution 1920x1080 position 1280 100 transform 90
      '';
      tools = [pkgs.grim pkgs.quickshell];
      # The build sandbox has no graphics card.
      start = "env QT_QUICK_BACKEND=software";
    };

    # The widget in noctalia's bar: state, history and eraser on two monitors.
    # `nix build` leaves its pictures in ./result.
    checks.voice-bar = inSway pkgs {
      name = "voice-bar";
      outputs = 2;
      script = "bar_in_sway.py";
      config = ''
        output HEADLESS-1 resolution 1280x720 position 0 0
        output HEADLESS-2 resolution 1280x720 position 1280 0
      '';
      tools = [pkgs.dbus pkgs.grim pkgs.quickshell self'.packages.myNoctalia];
      start = "env QT_QUICK_BACKEND=software dbus-run-session --config-file=${pkgs.dbus}/share/dbus-1/session.conf --";
      prepare = ''
        export NOCTALIA_CONFIG_DIR=/build/noctalia/ NOCTALIA_CACHE_DIR=/build/noctalia-cache/
        mkdir -p /build/noctalia/plugins /build/noctalia-cache
        cp -r --no-preserve=mode ${mkBarPlugin pkgs} /build/noctalia/plugins/voice
        echo '{"version":2,"states":{"voice":{"enabled":true}},"sources":[]}' > /build/noctalia/plugins.json
        # Or noctalia greets a new user with a window over the whole monitor.
        echo '{"changelogState":{"lastSeenVersion":"v${self'.packages.myNoctalia.version}"}}' > /build/noctalia-cache/shell-state.json
      '';
    };

    # Uses a window while the user's mouse and focus stay in another one.
    checks.voice-windows = inSway pkgs {
      name = "voice-windows";
      script = "windows_in_sway.py";
      config = "output HEADLESS-1 resolution 1280x720";
      tools = [pkgs.dbus pkgs.grim (mkForm pkgs)];
      # Without a bus of the machine, as in the build sandbox.
      start = "dbus-run-session --config-file=${pkgs.dbus}/share/dbus-1/session.conf --";
    };
  };
}
