# Shared by voice.nix (the desktop) and voice-phone.nix (the server and the phone).
{lib}: rec {
  release = "https://github.com/k2-fsa/sherpa-onnx/releases/download";

  # What the service reads: parakeet/ (speech to text), silero_vad.onnx (is
  # anybody speaking) and voice.onnx (text to speech). See notes.md before
  # changing one of them.
  unpacked = pkgs: name: hash:
    pkgs.fetchzip {
      url = "${release}/${name}.tar.bz2";
      inherit hash;
    };
  # Speech to text, and whether anybody speaks.
  earFiles = pkgs: {
    parakeet = unpacked pkgs "asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8" "sha256-uQ/Udq2GbyYId7Kkbh4bk2uPrFXQq7zoHMxxWs2+bZU=";
    "silero_vad.onnx" = pkgs.fetchurl {
      url = "${release}/asr-models/silero_vad.onnx";
      hash = "sha256-niRJ4Qh0ltjUyrqQfyPgvT942R+lUkebucI6wJy7H9Y=";
    };
  };
  # Text to speech.
  mouthFiles = pkgs: let
    voice = unpacked pkgs "tts-models/vits-piper-pl_PL-meski_wg_glos-medium" "sha256-IDsB/RVu0c6sZomiZlXWiPbFymhEKkPKVe7TRiOMFCo=";
  in {
    "voice.onnx" = "${voice}/pl_PL-meski_wg_glos-medium.onnx";
    "voice.onnx.json" = "${voice}/pl_PL-meski_wg_glos-medium.onnx.json";
  };
  mkModels = pkgs: pkgs.linkFarm "voice-models" (earFiles pkgs // mouthFiles pkgs);

  mkPython = pkgs: pkgs.python3.withPackages (p: [p.claude-agent-sdk p.dbus-fast p.numpy p.onnxruntime p.pathvalidate p.sherpa-onnx]);
  # Piper is packaged as a program only. Its module is taken from there, because
  # turning it into a library would compile it again.
  piperPath = pkgs: "${pkgs.piper-tts}/${pkgs.python3.sitePackages}";

  # Without what trains voices, makes a web server or reads Japanese: 4 GiB.
  smallPiper = pkgs:
    (pkgs.piper-tts.override {
      withAlignment = false;
      withHTTP = false;
      withJapanese = false;
      withTrain = false;
    }).overridePythonAttrs {
      # They import all of that.
      doCheck = false;
      pythonImportsCheck = ["piper"];
    };

  source = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.fileFilter (file: file.hasExt "py" || file.hasExt "qml") ./voice;
  };

  tests = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.intersection (lib.fileset.unions [./voice ./phone ./tests]) (lib.fileset.fileFilter (file: file.hasExt "py" || file.hasExt "qml") ./.);
  };
}
