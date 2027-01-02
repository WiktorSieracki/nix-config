{
  flake.modules.nixos.ollama = {
    config,
    pkgs,
    ...
  }: let
    # Same switch as blender. ollama-cuda is prebuilt on cache.nixos-cuda.org
    # (substituter added in nvidia.nix), so it is downloaded, not compiled.
    hasNvidia = builtins.elem "nvidia" config.services.xserver.videoDrivers;
  in {
    services.ollama = {
      enable = true;
      # The systemd unit also puts this `ollama` CLI on PATH. Daemon listens on
      # 127.0.0.1:11434 (local only, firewall closed) — local clients like `omp`
      # (llm-agents) talk to it over HTTP.
      package =
        if hasNvidia
        then pkgs.ollama-cuda
        else pkgs.ollama;
      environmentVariables = {
        # Daemon default is 4096, which real chats (esp. via open-webui) blow
        # past immediately: "request exceeds the available context size".
        # Clients can still request less per-call via num_ctx.
        OLLAMA_CONTEXT_LENGTH = "16384";
      };
    };
  };

  # No hard deps: hosts with the NVIDIA driver (desktopNixos enables `nvidia`)
  # get the CUDA build, every other machine the CPU one. kind=service: daemon +
  # API + CLI are testable in a VM.
  flake.featureMeta.ollama = {
    requires = [];
    kind = "service";
    provides = {
      units = ["ollama.service"];
      ports = [11434];
      systemBins = ["ollama"];
    };
  };

  # feature test: `provides` covers daemon + API port + CLI. The extra script
  # proves the CLI actually reaches the daemon and that the server reports the
  # version of the package the unit runs. No GPU in the VM, so this is the CPU
  # build; the CUDA one needs the real desktop.
  flake.featureTests.ollama = {
    testScript = ''
      machine.succeed("ollama list")
      unit = machine.succeed("systemctl show ollama -p ExecStart")
      version = machine.succeed("ollama --version 2>&1 | grep -oP 'version is \\K[0-9.]+'").strip()
      assert f"-ollama-{version}/bin/ollama" in unit, f"{version} not in {unit}"
      # Guard the raised default context window (see notes.md 2026-08-07).
      machine.succeed("systemctl show ollama -p Environment | grep -q OLLAMA_CONTEXT_LENGTH=16384")
    '';
  };
}
