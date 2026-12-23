{config, ...}: let
  inherit (config.flake.meta.programs) terminal;

  # The noctalia bar plugin (./noctalia-plugin), built like the todoist one:
  # node tests for the pure logic and a qmlformat parse of every QML file in
  # checkPhase, so a broken plugin fails the build instead of silently
  # vanishing from the bar.
  mkNoctaliaPlugin = pkgs:
    pkgs.stdenvNoCC.mkDerivation {
      pname = "noctalia-plugin-tailnet-devices";
      inherit (builtins.fromJSON (builtins.readFile ./noctalia-plugin/manifest.json)) version;
      src = ./noctalia-plugin;

      doCheck = true;
      nativeCheckInputs = [pkgs.nodejs pkgs.qt6.qtdeclarative];
      dontWrapQtApps = true;
      checkPhase = ''
        runHook preCheck
        node --test devices.test.mjs
        for f in *.qml; do qmlformat "$f" > /dev/null; done
        runHook postCheck
      '';

      # The terminal stays a bare name (as in noctalia's appLauncher): it is
      # the session's own ghostty, not a private copy.
      installPhase = ''
        runHook preInstall
        mkdir -p $out
        cp manifest.json devices.js *.qml $out/
        substituteInPlace $out/Main.qml \
          --replace-fail '@tailscale@' '${pkgs.lib.getExe pkgs.tailscale}' \
          --replace-fail '@ssh@' '${pkgs.lib.getExe pkgs.openssh}' \
          --replace-fail '@ping@' '${pkgs.lib.getExe' pkgs.iputils "ping"}' \
          --replace-fail '@wlcopy@' '${pkgs.wl-clipboard}/bin/wl-copy' \
          --replace-fail '@terminal@' '${terminal}'
        runHook postInstall
      '';
    };
in {
  # Which of my devices are online: one dot per device in the bar, a panel
  # with the details. Replaces the community `tailscale` plugin, which buried
  # exactly that under IPs and Taildrop buttons.
  flake.modules.homeManager.tailnet-devices = {
    config,
    lib,
    pkgs,
    ...
  }: {
    # Linked file by file (`recursive`) so the directory stays writable for
    # the settings.json noctalia keeps there; the bar slot is
    # `plugin:tailnet-devices` in noctalia.nix.
    xdg.configFile."noctalia/plugins/tailnet-devices" = {
      source = mkNoctaliaPlugin pkgs;
      recursive = true;
    };

    # noctalia loads only plugins flagged enabled in its runtime plugins.json.
    # The plugin this one replaces was installed by hand from the noctalia
    # store; switch it off so it stops polling in the background.
    home.activation.enableTailnetDevicesNoctaliaPlugin = lib.hm.dag.entryAfter ["writeBoundary"] ''
      f="${config.xdg.configHome}/noctalia/plugins.json"
      run mkdir -p "$(dirname "$f")"
      [ -s "$f" ] || run ${pkgs.coreutils}/bin/cp ${pkgs.writeText "plugins.json" ''{"version":2,"states":{},"sources":[]}''} "$f"
      run ${pkgs.coreutils}/bin/chmod u+w "$f"
      tmp=$(${pkgs.coreutils}/bin/mktemp)
      ${lib.getExe pkgs.jq} '
        .states."tailnet-devices" = ((.states."tailnet-devices" // {}) + {enabled: true})
        | if .states.tailscale then .states.tailscale.enabled = false else . end
      ' "$f" > "$tmp"
      run ${pkgs.coreutils}/bin/mv "$tmp" "$f"
    '';
  };

  flake.featureMeta.tailnet-devices = {
    requires = ["desktop" "tailscale"];
    kind = "config";
    provides.userFiles = [
      "~/.config/noctalia/plugins/tailnet-devices/manifest.json"
      "~/.config/noctalia/plugins/tailnet-devices/Main.qml"
    ];
  };

  # feature test: the logic tests run when the plugin is built. A VM can't join
  # a tailnet, so this guards what the plugin needs at runtime: real store
  # paths instead of placeholders, a tailscale client that answers in JSON, and
  # the flags in plugins.json (ours on, the replaced plugin off).
  flake.featureTests.tailnet-devices = {
    testScript = ''
      main = "/home/tester/.config/noctalia/plugins/tailnet-devices/Main.qml"
      machine.fail(f"grep -q '\"@' {main}")
      machine.succeed("systemctl start tailscaled.service")
      tailscale = machine.succeed(f"grep -oE '/nix/store/[^\"]+/bin/tailscale' {main}").strip()
      machine.wait_until_succeeds(f"su - tester -c '{tailscale} status --json' | jq -e .BackendState", timeout=60)

      plugins = "/home/tester/.config/noctalia/plugins.json"
      machine.succeed(f"jq -e '.states.\"tailnet-devices\".enabled == true' {plugins}")
      machine.succeed("su - tester -c 'touch ~/.config/noctalia/plugins/tailnet-devices/settings.json'")

      # An installed community plugin gets switched off by the next activation.
      machine.succeed(
          f"su - tester -c 'jq \".states.tailscale.enabled = true\" {plugins} > /tmp/p.json && cp /tmp/p.json {plugins}'"
      )
      machine.succeed("systemctl restart home-manager-tester.service")
      machine.succeed(f"jq -e '.states.tailscale.enabled == false' {plugins}")
    '';
    extraNixosModules = [
      ({pkgs, ...}: {environment.systemPackages = [pkgs.jq];})
    ];
  };
}
