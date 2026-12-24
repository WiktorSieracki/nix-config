{config, ...}: let
  inherit (config.flake) agentSkillsLib;

  # agent-sh/agent-workspace-linux: the sibling of computer-use-linux. Instead
  # of driving the real desktop (shared pointer, shared keyboard focus — the
  # agent and the human fight over one seat), the agent gets its own hidden
  # desktop (Xvfb + Openbox by default). You watch it from a noctalia bar
  # capsule that appears only while a workspace runs: live preview, pause and
  # stop (./noctalia-plugin). Not in nixpkgs; built from source.
  src = pkgs:
    pkgs.fetchFromGitHub {
      owner = "agent-sh";
      repo = "agent-workspace-linux";
      rev = "v0.8.0";
      hash = "sha256-LwjtkP8fSIUa0yb4YKAonDnIRRWkiTqFQRHqHH9OpJc=";
    };

  package = pkgs: let
    inherit (pkgs) lib;
    # Every program the X11 backend shells out to (doctor lists them as
    # blockers when missing): the hidden display, its window manager, input,
    # window metadata, screenshots, clipboard and the private session bus.
    runtimeTools = with pkgs; [
      xorg.xvfb
      openbox
      xdotool
      xorg.xauth
      xorg.xprop
      xorg.xwininfo
      xorg.xdpyinfo
      imagemagick
      xclip
      dbus
      bubblewrap
      coreutils
    ];
    # gpui dlopens its graphics and windowing stack at runtime.
    runtimeLibs = with pkgs; [
      vulkan-loader
      libGL
      wayland
      libxkbcommon
      xorg.libX11
      xorg.libxcb
      xorg.libXcursor
      xorg.libXi
      xorg.libXrandr
    ];
  in
    # gpui needs Rust 1.100 (`drop_guard`); nixpkgs still defaults to 1.99. Back
    # to plain `rustPlatform` once the default is 1.100 or newer.
    pkgs.rustPackages_1_100.rustPlatform.buildRustPackage {
      pname = "agent-workspace-linux";
      version = "0.8.0";
      src = src pkgs;
      cargoHash = "sha256-fjt65r9q4sERfjWY38WbROg6bYeHJlRgYkTCwz+0BHk=";

      # The workspace's private AT-SPI bus (the workspace_ui_* tools) starts the
      # registry from a hardcoded FHS path, and is silently skipped without it.
      postPatch = ''
        substituteInPlace src/session/private.rs \
          --replace-fail /usr/share/dbus-1/accessibility-services \
            ${pkgs.at-spi2-core}/share/dbus-1/accessibility-services
      '';

      # The suite starts real Xvfb/Wayland sessions and session buses, which
      # the build sandbox does not have; the feature test covers the binary.
      doCheck = false;

      nativeBuildInputs = with pkgs; [pkg-config makeWrapper];
      buildInputs = with pkgs; [
        fontconfig
        freetype
        openssl
        wayland
        libxkbcommon
        xorg.libX11
        xorg.libxcb
        xorg.xcbutil
        xorg.xcbutilimage
        xorg.xcbutilkeysyms
        xorg.xcbutilwm
      ];

      # Agent hosts such as t3code spawn the MCP server without the graphical
      # session's variables, and then the auto-opened viewer has no display to
      # open on. Borrow them from the systemd user environment when missing.
      postInstall = ''
        wrapProgram $out/bin/agent-workspace-linux \
          --prefix PATH : ${lib.makeBinPath runtimeTools} \
          --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath runtimeLibs} \
          --run 'if [ -z "''${WAYLAND_DISPLAY:-}" ]; then
            while IFS="=" read -r k v; do
              case "$k" in WAYLAND_DISPLAY|DISPLAY|XDG_CURRENT_DESKTOP|NIRI_SOCKET) export "$k=$v" ;; esac
            done < <(${pkgs.systemd}/bin/systemctl --user show-environment 2>/dev/null)
          fi'
      '';

      meta = {
        mainProgram = "agent-workspace-linux";
        license = lib.licenses.mit;
      };
    };
  # The bar plugin's only way in: status as compact JSON, a preview frame, the
  # live control mode, stop and the full viewer. A script rather than QML file
  # I/O, so all the knowledge of the runtime layout sits in one testable place.
  mkBarHelper = pkgs:
    pkgs.writeShellApplication {
      name = "agent-workspace-bar";
      runtimeInputs = with pkgs; [jq coreutils];
      text = ''
        awl=${pkgs.lib.getExe (package pkgs)}
        base="''${XDG_RUNTIME_DIR:-/tmp}/agent-workspace-linux"
        case "''${1:-}" in
          status)
            list=$("$awl" workspace list 2>/dev/null || echo '{"workspaces":[]}')
            mode=$(jq -r '.mode // "active"' "$base/mcp-control.json" 2>/dev/null || echo active)
            ws='[]'
            for id in $(jq -r '.workspaces[] | select(.running) | .id' <<<"$list"); do
              m=$(jq -c --arg id "$id" '.workspaces[] | select(.id == $id) | .manifest' <<<"$list")
              started=$(jq -r '.started_at_unix // 0' <<<"$m")
              # This session's latest action, minus the bar's own preview frames.
              # Paths come from the daemon's own manifest, never guessed from
              # XDG_RUNTIME_DIR, which differs between login paths.
              log=$(jq -r '.event_log_path // empty' <<<"$m")
              last=$(tail -n 300 "$log" 2>/dev/null | jq -sc --argjson s "$started" '
                map(select(.timestamp_unix >= $s
                  and (.kind != "screenshot" or ((.detail.path // "") | test("bar-frame") | not))))
                | last | if . then {kind, ts: .timestamp_unix} else null end') || last=null
              ws=$(jq -c --arg id "$id" --argjson m "$m" --argjson last "''${last:-null}" \
                '. + [{id: $id, purpose: ($m.purpose // ""), started: ($m.started_at_unix // 0), last: $last}]' <<<"$ws")
            done
            jq -nc --arg mode "$mode" --argjson now "$(date +%s)" --argjson ws "$ws" \
              '{now: $now, mode: $mode, workspaces: $ws}'
            ;;
          frame)
            id=''${2:?workspace id}
            dir=$("$awl" workspace list | jq -r --arg id "$id" '.workspaces[] | select(.id == $id) | .runtime_dir')
            out="$dir/bar-frame.png"
            # Written aside and renamed, so the panel never reads half a PNG.
            "$awl" workspace screenshot --id "$id" --output "$dir/bar-frame.tmp.png" >/dev/null
            mv -f "$dir/bar-frame.tmp.png" "$out"
            echo "$out"
            ;;
          mode)
            case "''${2:-}" in active | paused | read_only) ;; *) echo "mode: active|paused|read_only" >&2; exit 2 ;; esac
            mkdir -p "$base"
            tmp=$(mktemp "$base/.mcp-control.XXXXXX")
            jq -n --arg mode "$2" --argjson now "$(date +%s)" \
              '{mode: $mode, updated_at_unix: $now, updated_by: "noctalia-bar", reason: "Set from the noctalia bar"}' >"$tmp"
            mv -f "$tmp" "$base/mcp-control.json"
            ;;
          stop)
            "$awl" workspace stop --id "''${2:?workspace id}" >/dev/null
            ;;
          viewer)
            exec "$awl" viewer --id "''${2:?workspace id}" --exit-when-workspace-gone
            ;;
          *)
            echo "usage: agent-workspace-bar status|frame ID|mode MODE|stop ID|viewer ID" >&2
            exit 2
            ;;
        esac
      '';
    };

  # The noctalia bar plugin (./noctalia-plugin), built like the todoist one:
  # node tests for the pure logic and a qmlformat parse of every QML file in
  # checkPhase, so a broken plugin fails the build instead of silently
  # vanishing from the bar.
  mkNoctaliaPlugin = pkgs:
    pkgs.stdenvNoCC.mkDerivation {
      pname = "noctalia-plugin-agent-workspace";
      inherit (builtins.fromJSON (builtins.readFile ./noctalia-plugin/manifest.json)) version;
      src = ./noctalia-plugin;

      doCheck = true;
      nativeCheckInputs = [pkgs.nodejs pkgs.qt6.qtdeclarative];
      dontWrapQtApps = true;
      checkPhase = ''
        runHook preCheck
        node --test agentws.test.mjs
        for f in *.qml; do qmlformat "$f" > /dev/null; done
        runHook postCheck
      '';

      installPhase = ''
        runHook preInstall
        mkdir -p $out
        cp manifest.json agentws.js *.qml $out/
        substituteInPlace $out/Main.qml \
          --replace-fail '@bar@' '${pkgs.lib.getExe (mkBarHelper pkgs)}'
        runHook postInstall
      '';
    };
in {
  flake.modules.homeManager.agent-workspace-linux = {
    pkgs,
    lib,
    config,
    ...
  }: let
    pkg = package pkgs;
    server = builtins.toJSON {
      type = "stdio";
      command = lib.getExe pkg;
      # --headless: no GPUI viewer window pops up anywhere. The noctalia bar
      # plugin is the monitor instead (and can still open the viewer).
      args = ["mcp" "--headless"];
    };
  in {
    home.packages = [pkg (mkBarHelper pkgs)];

    # Linked file by file (`recursive`) so the directory stays writable for
    # the settings.json noctalia keeps there; the bar slot is
    # `plugin:agent-workspace` in noctalia.nix.
    xdg.configFile."noctalia/plugins/agent-workspace" = {
      source = mkNoctaliaPlugin pkgs;
      recursive = true;
    };

    # noctalia loads only plugins flagged enabled in its runtime plugins.json.
    home.activation.enableAgentWorkspaceNoctaliaPlugin = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.xdg.configHome}/noctalia/plugins.json"
      run mkdir -p "$(dirname "$f")"
      [ -s "$f" ] || run ${pkgs.coreutils}/bin/cp ${pkgs.writeText "plugins.json" ''{"version":2,"states":{},"sources":[]}''} "$f"
      run ${pkgs.coreutils}/bin/chmod u+w "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp)
      ${lib.getExe pkgs.jq} '.states."agent-workspace" = ((.states."agent-workspace" // {}) + {enabled: true})' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';

    # 97 MCP tools; the skill keeps them out of context and routes the agent
    # through orient → start → observe → act → stop.
    home.file = agentSkillsLib.links {
      agent-workspace-linux = src pkgs + "/skills/agent-workspace-linux";
    };

    # Same merge as computer-use-linux: ~/.claude.json is Claude Code's own
    # mutable state, so only this server's entry is written.
    home.activation.registerAgentWorkspaceLinuxMcp = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.home.homeDirectory}/.claude.json"
      [ -s "$f" ] || echo '{}' > "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp "$f.XXXXXX")
      ${lib.getExe pkgs.jq} --argjson server '${server}' \
        '.mcpServers["agent-workspace-linux"] = $server' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';
  };

  # Registers itself with Claude Code. Not `desktop`: the hidden workspace is
  # its own Xvfb display, so the whole loop (start, launch, act, screenshot)
  # runs in a headless VM — which is exactly what the test exercises.
  flake.cachePackages.agent-workspace-linux = package;

  flake.featureMeta.agent-workspace-linux = {
    requires = ["claude-code"];
    kind = "cli";
    provides = {
      userBins = ["agent-workspace-linux" "agent-workspace-bar"];
      userFiles = [
        "~/.claude/skills/agent-workspace-linux/SKILL.md"
        "~/.config/noctalia/plugins/agent-workspace/manifest.json"
        "~/.config/noctalia/plugins/agent-workspace/Main.qml"
      ];
    };
  };

  # feature test: a real round trip in a VM with no graphical session — start
  # a hidden workspace, launch a GUI app into it, find its window, type into
  # it, screenshot it, stop. Along the way the bar helper must report the
  # workspace (and its latest action) while it runs and drop it once stopped,
  # since that is what shows and hides the bar capsule. Plus the plugin
  # install, the MCP handshake and the headless ~/.claude.json entry.
  flake.featureTests.agent-workspace-linux = {
    extraNixosModules =
      agentSkillsLib.testModules
      ++ [({pkgs, ...}: {environment.systemPackages = [pkgs.jq pkgs.xterm];})];
    testScript =
      agentSkillsLib.testScript
      + ''
        awl = "su - tester -c 'agent-workspace-linux {}'".format
        machine.succeed(awl("doctor") + " | tee /tmp/doctor.json")

        machine.succeed(awl("workspace start --ack-hidden-workspace --purpose test"))
        machine.succeed(awl("workspace launch --name term -- xterm"))
        machine.wait_until_succeeds(awl("workspace windows") + " | grep -qi xterm", timeout=60)
        machine.succeed(awl("workspace observe --screenshot --output /tmp/ws.png"))
        machine.succeed("test -s /tmp/ws.png")

        bar = "su - tester -c 'agent-workspace-bar {}'".format
        machine.succeed(awl("workspace key Return"))
        status = machine.succeed(bar("status"))
        machine.succeed(
            f"echo '{status.strip()}' | jq -e '.workspaces | length == 1 and .[0].purpose == \"test\" and .[0].last.kind == \"key\"'"
        )
        # The panel's own preview frames must not count as the agent acting.
        frame = machine.succeed(bar("frame default")).strip()
        machine.succeed(f"test -s {frame}")
        # The workspace's own accessibility bus came up (patched registry path).
        machine.succeed(f"test -s $(dirname {frame})/atspi-address")
        machine.succeed(bar("status") + " | jq -e '.workspaces[0].last.kind == \"key\"'")
        machine.succeed(bar("mode paused"))
        machine.succeed(bar("status") + " | jq -e '.mode == \"paused\"'")
        machine.succeed(bar("mode active"))
        machine.fail(bar("mode bogus"))

        machine.succeed(bar("stop default"))
        machine.succeed(bar("status") + " | jq -e '.workspaces == []'")

        # Plugin installed with real store paths, enabled for noctalia.
        main = "/home/tester/.config/noctalia/plugins/agent-workspace/Main.qml"
        machine.fail(f"grep -q '\"@' {main}")
        machine.succeed(f"grep -oE '/nix/store/[^\"]+/bin/agent-workspace-bar' {main}")
        machine.succeed("su - tester -c \"jq -e '.states.\\\"agent-workspace\\\".enabled == true' ~/.config/noctalia/plugins.json\"")

        cmd = machine.succeed(
            "jq -r '.mcpServers[\"agent-workspace-linux\"].command' ~tester/.claude.json"
        ).strip()
        machine.succeed(f"test -x {cmd}")
        machine.succeed("jq -e '.mcpServers[\"agent-workspace-linux\"].args == [\"mcp\", \"--headless\"]' ~tester/.claude.json")
        machine.succeed(
            "printf '%s\\n' "
            "'{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"0\"}}}' "
            "'{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}' "
            "'{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}' "
            f"| su - tester -c 'timeout 30 {cmd} mcp' > /tmp/mcp.out"
        )
        tools = machine.succeed("jq -r 'select(.id == 2) | .result.tools[].name' /tmp/mcp.out").split()
        for tool in ["workspace_start", "workspace_click", "workspace_type_text", "workspace_screenshot", "workspace_ui_tree", "workspace_stop"]:
            assert tool in tools, f"tool {tool} missing: {tools}"
      '';
  };
}
