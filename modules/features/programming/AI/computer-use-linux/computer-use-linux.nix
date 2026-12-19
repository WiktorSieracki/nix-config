{config, ...}: let
  inherit (config.flake) agentSkillsLib;

  # Claude Code's built-in `computer-use` MCP server is macOS-only, so desktop
  # control on Linux comes from agent-sh/computer-use-linux: a Rust MCP server
  # with AT-SPI trees, screenshots, niri-aware window targeting and uinput
  # input. Not in nixpkgs. The upstream Claude plugin downloads prebuilt
  # binaries into a private cache, which is exactly what we don't want on NixOS,
  # so it is built from source and registered as a plain stdio MCP server.
  src = pkgs:
    pkgs.fetchFromGitHub {
      owner = "agent-sh";
      repo = "computer-use-linux";
      rev = "v0.7.49";
      hash = "sha256-7tjEYla8l86n0OuOJCY0U33qUmpgtV+INEBuTQOGkQE=";
    };

  package = pkgs:
    pkgs.rustPlatform.buildRustPackage {
      pname = "computer-use-linux";
      version = "0.7.49";
      src = src pkgs;
      cargoHash = "sha256-qxyuguEdgmnS+v405AlEURHJ1apl9pmiEfLvOhN7HfY=";

      # 34 of ~740 unit tests need a session bus, a private root-owned /tmp or
      # short socket paths — none of which the build sandbox has (notes.md).
      doCheck = false;

      nativeBuildInputs = [pkgs.makeWrapper];

      # xkbcommon-dl dlopens libxkbcommon at runtime (keymap for typed text),
      # and literal text on niri goes through `wtype`; both must resolve no
      # matter which environment the MCP host spawns the server in.
      postInstall = ''
        wrapProgram $out/bin/computer-use-linux \
          --prefix LD_LIBRARY_PATH : ${pkgs.lib.makeLibraryPath [pkgs.libxkbcommon]} \
          --prefix PATH : ${pkgs.lib.makeBinPath [pkgs.wtype]}
      '';

      meta.mainProgram = "computer-use-linux";
    };
in {
  flake.modules.nixos.computer-use-linux = {pkgs, ...}: {
    # The AT-SPI bus: without it `org.a11y.Bus` is not activatable and the
    # server can read no accessibility tree (doctor's first blocker).
    services.gnome.at-spi2-core.enable = true;

    # The HM half sets toolkit-accessibility through dconf, whose activation
    # step dies without the dconf service.
    programs.dconf.enable = true;

    # Pointer input on niri goes through an absolute uinput device; niri has no
    # RemoteDesktop portal. `uaccess` hands /dev/uinput to whoever holds the
    # active seat via a logind ACL, so the feature needs no group that would tie
    # it to a login. It has to sort before 73-seat-late.rules, which is why it
    # is a rules package and not services.udev.extraRules (99-local.rules).
    boot.kernelModules = ["uinput"];
    services.udev.packages = [
      (pkgs.writeTextFile {
        name = "computer-use-linux-uinput-rules";
        destination = "/lib/udev/rules.d/70-computer-use-linux-uinput.rules";
        text = ''
          KERNEL=="uinput", SUBSYSTEM=="misc", TAG+="uaccess", OPTIONS+="static_node=uinput"
        '';
      })
    ];
  };

  flake.modules.homeManager.computer-use-linux = {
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

    # GTK/Chromium apps expose their AT-SPI tree only while this is on; it is
    # what `computer-use-linux setup` would flip at runtime.
    dconf.settings."org/gnome/desktop/interface".toolkit-accessibility = true;

    # The upstream skill teaches the agent the tool set and its safety rules.
    home.file = agentSkillsLib.links {
      computer-use-linux = src pkgs + "/skills/computer-use-linux";
    };

    # User-scope MCP servers live in ~/.claude.json, which Claude Code rewrites
    # constantly, so it can't be a store file. Merge just our entry in; the
    # command is a store path, so every activation repoints it at this build.
    home.activation.registerComputerUseLinuxMcp = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.home.homeDirectory}/.claude.json"
      [ -s "$f" ] || echo '{}' > "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp "$f.XXXXXX")
      ${lib.getExe pkgs.jq} --argjson server '${server}' \
        '.mcpServers["computer-use-linux"] = $server' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';
  };

  # Registers itself with Claude Code, so it needs it. Not `desktop`: the CLI
  # (doctor, the MCP handshake) runs headless, and that is what the test checks.
  flake.featureMeta.computer-use-linux = {
    requires = ["claude-code"];
    kind = "cli";
    provides = {
      userBins = ["computer-use-linux"];
      userFiles = ["~/.claude/skills/computer-use-linux/SKILL.md"];
      files = ["/etc/udev/rules.d/70-computer-use-linux-uinput.rules"];
    };
  };

  # feature test: the VM has no graphical session, so this proves everything
  # short of driving a real desktop — the server answers the MCP handshake and
  # lists its tools, ~/.claude.json points at a runnable binary, and the
  # wrapper's dlopen'd libxkbcommon resolves.
  flake.featureTests.computer-use-linux = {
    extraNixosModules =
      agentSkillsLib.testModules
      ++ [({pkgs, ...}: {environment.systemPackages = [pkgs.jq];})];
    testScript =
      agentSkillsLib.testScript
      + ''
        machine.succeed("su - tester -c 'computer-use-linux --help'")
        machine.succeed(
            "su - tester -c 'computer-use-linux doctor' | jq -e '.readiness.can_register_mcp_tools'"
        )

        # The registered command really is this build and starts.
        cmd = machine.succeed(
            "jq -r '.mcpServers[\"computer-use-linux\"].command' ~tester/.claude.json"
        ).strip()
        machine.succeed(f"test -x {cmd}")

        # MCP over stdio: initialize, then tools/list must name the core tools.
        machine.succeed(
            "printf '%s\\n' "
            "'{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"0\"}}}' "
            "'{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}' "
            "'{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}' "
            f"| su - tester -c 'timeout 20 {cmd} mcp' > /tmp/mcp.out"
        )
        tools = machine.succeed("jq -r 'select(.id == 2) | .result.tools[].name' /tmp/mcp.out").split()
        for tool in ["doctor", "screenshot", "click", "type_text", "list_windows"]:
            assert tool in tools, f"tool {tool} missing: {tools}"
      '';
  };
}
