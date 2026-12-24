{
  config,
  inputs,
  ...
}: let
  inherit (config.flake) agentSkillsLib;

  # trycua/cua's `cua` CLI: disposable local sandboxes (a Linux desktop VM) an
  # agent can drive without touching the real desktop, plus a stdio MCP server
  # for them. Upstream's flake only packages cua-driver, so this takes the
  # release tarball. Only `cua` itself is dynamic; cua-netgw (the per-VM network
  # gateway, shipped since 0.33.8), cua-spacesd and
  # cua-microvm-init (both injected into guests) are static and must stay
  # untouched, next to `cua`, which looks for them beside its own executable.
  version = "0.34.10";

  package = pkgs: let
    unwrapped = pkgs.stdenv.mkDerivation {
      pname = "cua-cli";
      inherit version;
      src = pkgs.fetchurl {
        url = "https://github.com/trycua/cua/releases/download/cua-sdk-v${version}/cua-${version}-linux-x64-gnu.tar.gz";
        hash = "sha256-BsOylT8raZeNJUD/ISGGZEPmomphFrgC/ZCaVdyEDjo=";
      };
      sourceRoot = ".";
      nativeBuildInputs = [pkgs.autoPatchelfHook];
      buildInputs = [pkgs.stdenv.cc.cc.lib];
      dontStrip = true;
      installPhase = ''
        runHook preInstall
        install -Dm755 cua $out/libexec/cua/cua
        install -Dm755 cua-netgw $out/libexec/cua/cua-netgw
        install -Dm755 cua-spacesd-linux-x86_64 $out/libexec/cua/cua-spacesd-linux-x86_64
        install -Dm755 cua-microvm-init $out/libexec/cua/cua-microvm-init
        runHook postInstall
      '';
      meta.platforms = ["x86_64-linux"];
    };
  in
    pkgs.runCommand "cua-${version}" {
      nativeBuildInputs = [pkgs.makeWrapper];
      meta.mainProgram = "cua";
    } ''
      # - qemu + passt (pasta): the VM runtime and its user-mode network. The
      #   container runtime does not work on NixOS (notes.md), so VM is the
      #   default kind. A flag or ~/.cua/config.toml still overrides these
      #   defaults (--set-default).
      # - telemetry is on by default upstream; CUA_TELEMETRY and DO_NOT_TRACK
      #   both turn it off, CUA_SPACESD_TELEMETRY the guests' too.
      # - relay.spaces would announce local sandboxes to cua.ai's relay, and
      #   pool.auto keeps warm VMs around in the background. Neither is wanted
      #   for a local-only setup.
      makeWrapper ${unwrapped}/libexec/cua/cua $out/bin/cua \
        --prefix PATH : ${pkgs.lib.makeBinPath [pkgs.qemu_kvm pkgs.passt]} \
        --set CUA_TELEMETRY off \
        --set DO_NOT_TRACK 1 \
        --set CUA_SPACESD_TELEMETRY off \
        --set-default CUA_DEFAULT_ON local \
        --set-default CUA_DEFAULT_KIND vm \
        --set-default CUA_RELAY_SPACES off \
        --set-default CUA_POOL_AUTO off
    '';

  # The MCP server's full surface is ~200 tools (cloud, Spaces, relay,
  # volumes); local sandboxes need only these two groups (49 tools).
  mcpPermissions = "sandbox:all,computer:all";
in {
  # No NixOS half: the QEMU runtime needs only /dev/kvm, which NixOS already
  # opens to every user (crw-rw-rw-).
  flake.modules.homeManager.cua-sandbox = {
    pkgs,
    lib,
    config,
    ...
  }: let
    pkg = package pkgs;
    server = builtins.toJSON {
      type = "stdio";
      command = lib.getExe pkg;
      args = ["mcp" "--permissions" mcpPermissions];
    };
  in {
    home.packages = [pkg];

    # Upstream's sandbox skill, from the pinned source instead of
    # `cua connect`, which would fetch and link it at runtime.
    home.file = agentSkillsLib.links {
      cua-sandboxes = inputs.cua + "/libs/cua/skills/cua-sandboxes";
    };

    # Same merge as cua-driver: ~/.claude.json is rewritten by Claude Code, so
    # only our entry is set, and every activation repoints it at this build.
    home.activation.registerCuaSandboxMcp = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.home.homeDirectory}/.claude.json"
      [ -s "$f" ] || echo '{}' > "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp "$f.XXXXXX")
      ${lib.getExe pkgs.jq} --argjson server '${server}' \
        '.mcpServers["cua"] = $server' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';
  };

  flake.featureMeta.cua-sandbox = {
    requires = ["claude-code"];
    kind = "cli";
    provides = {
      userBins = ["cua"];
      userFiles = ["~/.claude/skills/cua-sandboxes/SKILL.md"];
    };
  };

  # feature test: no nested KVM or registry in CI, so this stops short of
  # booting a sandbox: the wrapper's defaults and telemetry switch take effect,
  # the QEMU runtime is found, ~/.claude.json points at this build, and the MCP
  # server answers with exactly the sandbox and computer tools.
  flake.featureTests.cua-sandbox = {
    extraNixosModules =
      agentSkillsLib.testModules
      ++ [({pkgs, ...}: {environment.systemPackages = [pkgs.jq];})];
    testScript =
      agentSkillsLib.testScript
      + ''
        machine.succeed("su - tester -c 'cua --version' | grep -q '^cua '")
        out = machine.succeed("su - tester -c 'cua telemetry status'")
        assert "Usage telemetry: off" in out, out
        out = machine.succeed("su - tester -c 'cua config list'")
        for key, value in [("default.kind", "vm"), ("relay.spaces", "off"), ("pool.auto", "off")]:
            line = next(l for l in out.splitlines() if l.startswith(key))
            assert line.split()[1] == value, line
        machine.succeed("su - tester -c 'cua runtime doctor' | grep -E '^qemu +ok'")

        cmd = machine.succeed("jq -r '.mcpServers.cua.command' ~tester/.claude.json").strip()
        machine.succeed(f"test -x {cmd}")
        machine.succeed(
            "(printf '%s\\n' "
            "'{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"0\"}}}' "
            "'{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}' "
            "'{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}'; sleep 5) "
            f"| su - tester -c 'timeout 30 {cmd} mcp --permissions ${mcpPermissions}' > /tmp/mcp.out"
        )
        tools = machine.succeed("jq -r 'select(.id == 2) | .result.tools[].name' /tmp/mcp.out").split()
        for tool in ["sandbox_create", "sandbox_delete", "computer_screenshot", "computer_click"]:
            assert tool in tools, f"tool {tool} missing: {tools}"
        assert not any(t.startswith("cloud_") for t in tools), tools
      '';
  };
}
