# "Hej Claude" while the desktop is off: an old phone listens and speaks, and this
# server holds the conversation. Notes: phone/notes.md. voice.nix is the same assistant on the desktop.
{lib, ...}: let
  shared = import ./_package.nix {inherit lib;};
  inherit (shared) earFiles mouthFiles smallPiper source;
  port = 8765;

  # No sherpa-onnx: the ears are in the phone.
  mkPython = pkgs: pkgs.python3.withPackages (p: [p.claude-agent-sdk p.dbus-fast p.numpy p.onnxruntime p.pathvalidate]);
  pythonPath = pkgs: "${source}:${smallPiper pkgs}/${pkgs.python3.sitePackages}";
  mkMouth = pkgs: pkgs.linkFarm "voice-mouth" (mouthFiles pkgs);

  mkVoice = pkgs:
    pkgs.writeShellApplication {
      name = "voice";
      runtimeEnv = {
        PYTHONPATH = pythonPath pkgs;
        PYTHONDONTWRITEBYTECODE = "1";
        VOICE_MODELS = "${mkMouth pkgs}";
      };
      text = ''exec ${mkPython pkgs}/bin/python3 -m voice "$@"'';
    };

  # The library for Termux, from the same release as the one in nixpkgs, with which
  # the tests run.
  termux = pkgs:
    pkgs.fetchzip {
      url = "${shared.release}/v2.0.4/sherpa-onnx-v2.0.4-android-aarch64-termux-shared.tar.bz2";
      hash = "sha256-qlhH+ASOEMKJQ2qzRytdrMUvkELfechxblLNH7PHP3w=";
    };

  # ~/voice-phone on the phone, without the models.
  mkBundle = pkgs: libraries:
    pkgs.runCommandCC "voice-phone" {} ''
      mkdir -p $out/lib
      ln -s ${libraries}/lib/*.so $out/lib/
      cp ${./phone/voice_phone.py} $out/voice_phone.py
      cp ${./phone/boot.sh} $out/boot.sh
      echo "autospawn = no" > $out/client.conf
      cp ${./voice/phrases.py} $out/phrases.py
      cp ${./voice/tuning.py} $out/tuning.py
      cc -I${termux pkgs}/include ${./phone/layout.c} -o layout
      ./layout > $out/layout.json
    '';
  mkEars = pkgs: pkgs.linkFarm "voice-ears" (earFiles pkgs);

  mkInstall = pkgs: bundle: models:
    pkgs.writeShellApplication {
      name = "voice-phone-install";
      runtimeInputs = [pkgs.openssh pkgs.gnutar];
      runtimeEnv = {
        BUNDLE = "${bundle}";
        MODELS = "${models}";
      };
      text = builtins.readFile ./phone/install.sh;
    };

  test = pkgs: name: files:
    pkgs.runCommand name {nativeBuildInputs = [(mkPython pkgs)];} ''
      # The same version on the phone as in this test.
      for lib in ${termux pkgs}/lib ${pkgs.sherpa-onnx}/lib; do
        grep -aqF ${pkgs.sherpa-onnx.version} $lib/libsherpa-onnx-c-api.so
      done
      cp -r ${mkBundle pkgs pkgs.sherpa-onnx} bundle
      chmod -R u+w bundle
      ln -s ${mkEars pkgs} bundle/models
      cp -r ${./tests_phone} tests_phone
      export HOME=$PWD PYTHONPATH=$PWD:$PWD/bundle:${pythonPath pkgs} VOICE_MODELS=${mkMouth pkgs}
      python3 -m unittest discover -s tests_phone -t . -p '${files}' -v 2>&1 | tee $out
    '';
in {
  # Compiled here: no public cache has Piper without these parts.
  flake.cachePackages.piper-tts-small = smallPiper;

  flake.modules.nixos.voice-phone.networking.firewall.interfaces.tailscale0.allowedTCPPorts = [port];

  flake.modules.homeManager.voice-phone = {
    pkgs,
    lib,
    ...
  }: {
    home.packages = [(mkVoice pkgs)];

    systemd.user.services.voice = {
      Unit.Description = "Talk to Claude Code through a phone, while the desktop is off";
      Install.WantedBy = ["default.target"];
      Service = {
        ExecStart = "${lib.getExe (mkVoice pkgs)} serve";
        Environment = [
          # Claude Code and what it runs come from the user's own profile.
          "PATH=/run/wrappers/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin"
          # Its name in the tailnet. Nobody else is answered.
          "VOICE_PHONE=galaxy-a71"
        ];
        LimitCORE = 0;
        Restart = "always";
        RestartSec = 5;
      };
    };
  };

  flake.featureMeta.voice-phone = {
    requires = ["claude-code" "tailscale"];
    kind = "service";
    provides = {
      userBins = ["voice"];
      userUnits = ["voice.service"];
    };
  };

  # feature test: a machine that is in no tailnet, like the server right after it was
  # installed. The line to the phone is tested below.
  flake.featureTests.voice-phone = {
    extraNixosModules = [{virtualisation.memorySize = 2048;}];
    testScript = ''
      def user(command):
          return f"su - tester -c 'XDG_RUNTIME_DIR=/run/user/$(id -u) {command}'"

      machine.wait_until_succeeds(user("voice status"), timeout=120)
      assert machine.succeed(user("voice status")).strip() == "waiting"
      assert machine.succeed(user("voice off")).strip() == "off"
      assert machine.succeed(user("voice toggle")).strip() == "waiting"
      # Without the tailnet it waits for it. It never listens on another address.
      machine.sleep(5)
      machine.fail("ss -Hltn | grep -q :${toString port}")
      restarts = machine.succeed(user("systemctl --user show -P NRestarts voice")).strip()
      assert restarts == "0", restarts
      # The port is open towards the tailnet and nowhere else.
      rules = [line for line in machine.succeed("iptables-save").splitlines() if "${toString port}" in line]
      assert rules and all("-i tailscale0" in line for line in rules), rules
    '';
  };

  perSystem = {pkgs, ...}: {
    packages.voice-phone-install = mkInstall pkgs (mkBundle pkgs (termux pkgs)) (mkEars pkgs);

    # The installer, with this machine as the phone: twice, then one that hears nothing.
    checks.voice-phone-install = let
      install = mkInstall pkgs (mkBundle pkgs (termux pkgs)) (pkgs.writeTextDir "silero_vad.onnx" "model");
    in
      pkgs.runCommand "voice-phone-install-ok" {nativeBuildInputs = [install pkgs.util-linux];} ''
        export HOME=$PWD/home VOICE_SSH=$PWD/bin/ssh PATH=$PWD/bin:$PATH
        mkdir bin home
        printf '#!%s\nfor last; do :; done\nexec sh -c "$last"\n' ${pkgs.runtimeShell} > bin/ssh
        printf '#!%s\necho "$@" >> $HOME/ran; test ! -e $HOME/deaf\n' ${pkgs.runtimeShell} > bin/python3
        # Python is there already, PulseAudio is not.
        printf '#!%s\necho "$@" > $HOME/pkg; install -m 755 $0 ''${0%%/*}/pulseaudio\n' ${pkgs.runtimeShell} > bin/pkg
        chmod +x bin/*

        voice-phone-install | grep "copying the models"
        grep -qx "install -y python pulseaudio" home/pkg
        cmp home/voice-phone/voice_phone.py ${./phone/voice_phone.py}
        test -x home/.termux/boot/voice-phone -a -s home/voice-phone/lib/libsherpa-onnx-c-api.so
        grep -q "voice_phone.py check" home/ran

        # The one that runs holds this lock, and has to go.
        flock home/voice-phone/lock sh -c 'echo $$ > home/voice-phone/lock; exec sleep 60' &
        sleep 1
        if voice-phone-install | grep "copying the models"; then exit 1; fi
        flock -n home/voice-phone/lock true

        touch home/deaf
        if voice-phone-install; then exit 1; fi
        touch $out
      '';

    # The rules of each end.
    checks.voice-phone-rules = test pkgs "voice-phone-rules" "test_[cs]*.py";

    # Both ends over a real connection with the real models. The phone's program runs
    # as it does on the phone; only its microphone, its speaker and Claude are made up.
    checks.voice-phone-line = test pkgs "voice-phone-line" "test_whole.py";
  };
}
