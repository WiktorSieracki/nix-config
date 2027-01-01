{
  config,
  inputs,
  lib,
  ...
}: let
  inherit (config.flake) agentSkillsLib;

  # trycua/cua's Cua Driver: a Rust MCP server that drives the real desktop in
  # the background (AT-SPI actions, no focus theft) and falls back to a brief,
  # self-restoring foreground step only for real keyboard input. It replaced
  # computer-use-linux on niri (notes.md has the side-by-side test). Upstream's
  # flake builds it with crane; it deliberately does not follow our nixpkgs, so
  # its pinned toolchain is what upstream CI tests.
  upstream = pkgs: inputs.cua.packages.${pkgs.stdenv.hostPlatform.system}.cua-driver;

  # Every way the binary reaches out on its own is switched off here, so no
  # activation or launch path can re-enable it:
  # - telemetry is on by default upstream (CUA_DRIVER_RS_TELEMETRY_ENABLED,
  #   CUA_TELEMETRY_ENABLED and the generic DO_NOT_TRACK all gate it);
  # - the update check would offer `update --apply`, which replaces the binary
  #   with a curl|bash install, the opposite of a Nix-managed one.
  # CUA_DRIVER_RS_ENABLE_WAYLAND selects the native Wayland backend. Without it
  # the driver only sees XWayland clients on niri.
  package = pkgs:
    pkgs.symlinkJoin {
      name = "cua-driver-${(upstream pkgs).version or "unstable"}";
      paths = [(upstream pkgs)];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        wrapProgram $out/bin/cua-driver \
          --set CUA_DRIVER_RS_TELEMETRY_ENABLED false \
          --set CUA_TELEMETRY_ENABLED false \
          --set DO_NOT_TRACK 1 \
          --set CUA_DRIVER_RS_UPDATE_CHECK false \
          --set CUA_DRIVER_RS_ENABLE_WAYLAND 1
      '';
      meta.mainProgram = "cua-driver";
    };
in {
  # The live sandbox (modules/hosts/sandbox) drives its guest with this same
  # wrapped build, so the telemetry and Wayland settings live in one place.
  # Its own option because `flake.lib` has a single writer (hosts/configurations.nix).
  options.flake.cuaDriverPackage = lib.mkOption {
    type = lib.types.functionTo lib.types.package;
    readOnly = true;
    description = "pkgs -> the wrapped cua-driver (telemetry off, native Wayland backend).";
  };
  config.flake.cuaDriverPackage = package;

  # Upstream has no binary cache. The wrapper is cheap to build, the Rust
  # program under it takes 20 minutes.
  config.flake.cachePackages.cua-driver = upstream;

  config.flake.modules.nixos.cua-driver = {
    # The AT-SPI bus: without it `org.a11y.Bus` is not activatable and the
    # driver can read no accessibility tree, which is its main way to act in the
    # background.
    services.gnome.at-spi2-core.enable = true;

    # The HM half sets toolkit-accessibility through dconf, whose activation
    # step dies without the dconf service.
    programs.dconf.enable = true;
  };

  config.flake.modules.homeManager.cua-driver = {
    pkgs,
    lib,
    config,
    ...
  }: let
    pkg = package pkgs;
    server = builtins.toJSON {
      type = "stdio";
      command = lib.getExe pkg;
      args = ["mcp"];
    };
  in {
    home.packages = [pkg];

    # GTK/Chromium apps expose their AT-SPI tree only while this is on.
    dconf.settings."org/gnome/desktop/interface".toolkit-accessibility = true;

    # Upstream's skill pack, straight from the pinned source instead of
    # `cua-driver skills install`, which would fetch it at runtime.
    home.file = agentSkillsLib.links {
      cua-driver = inputs.cua + "/libs/cua-driver/rust/Skills/cua-driver";
    };

    # User-scope MCP servers live in ~/.claude.json, which Claude Code rewrites
    # constantly, so it can't be a store file. Merge just our entry in; the
    # command is a store path, so every activation repoints it at this build.
    home.activation.registerCuaDriverMcp = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.home.homeDirectory}/.claude.json"
      [ -s "$f" ] || echo '{}' > "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp "$f.XXXXXX")
      ${lib.getExe pkgs.jq} --argjson server '${server}' \
        '.mcpServers["cua-driver"] = $server' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';
  };

  # Registers itself with Claude Code, so it needs it. Not `desktop`: the CLI
  # and the MCP handshake run headless, and that is what the test checks.
  config.flake.featureMeta.cua-driver = {
    requires = ["claude-code"];
    kind = "cli";
    provides = {
      userBins = ["cua-driver"];
      userFiles = ["~/.claude/skills/cua-driver/SKILL.md"];
    };
  };

  # feature test: the VM has no graphical session, so this proves everything
  # short of driving a real desktop: the wrapper really disables telemetry,
  # ~/.claude.json points at a runnable binary, and the server answers the MCP
  # handshake with its packed tool surface.
  config.flake.featureTests.cua-driver = {
    extraNixosModules =
      agentSkillsLib.testModules
      ++ [({pkgs, ...}: {environment.systemPackages = [pkgs.jq];})];
    testScript =
      agentSkillsLib.testScript
      + ''
        machine.succeed("su - tester -c 'cua-driver --version' | grep -q '^cua-driver '")
        out = machine.succeed("su - tester -c 'cua-driver telemetry status'")
        assert "Telemetry: disabled" in out, out

        # The registered command really is this build and starts.
        cmd = machine.succeed(
            "jq -r '.mcpServers[\"cua-driver\"].command' ~tester/.claude.json"
        ).strip()
        machine.succeed(f"test -x {cmd}")

        # MCP over stdio: initialize, then tools/list must name the packed surface.
        machine.succeed(
            "printf '%s\\n' "
            "'{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"0\"}}}' "
            "'{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}' "
            "'{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}' "
            f"| su - tester -c 'timeout 30 {cmd} mcp' > /tmp/mcp.out"
        )
        tools = machine.succeed("jq -r 'select(.id == 2) | .result.tools[].name' /tmp/mcp.out").split()
        for tool in ["apps", "computer"]:
            assert tool in tools, f"tool {tool} missing: {tools}"
      '';
  };
}
