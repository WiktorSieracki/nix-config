{
  flake.modules.nixos.localsend = {
    pkgs,
    lib,
    ...
  }: {
    environment.systemPackages = with pkgs; [
      localsend
    ];
    # Autostart: localsend only receives while it is running, so the session
    # brings it up itself. `--hidden` starts it straight into the tray instead of
    # popping a window over the workspace on every login.
    environment.etc."xdg/autostart/localsend.desktop".text = ''
      [Desktop Entry]
      Type=Application
      Name=LocalSend
      Icon=localsend
      Exec=${lib.getExe' pkgs.localsend "localsend_app"} --hidden
    '';
    networking.firewall = {
      allowedTCPPorts = [53317];
      allowedUDPPorts = [53317];
    };
  };

  flake.featureMeta.localsend = {
    requires = ["desktop"];
    kind = "gui";
    # localsend's actual executable is `localsend_app` (upstream Flutter naming).
    provides = {
      systemBins = ["localsend_app"];
      files = ["/etc/xdg/autostart/localsend.desktop"];
    };
  };

  # feature test: the firewall ports this feature opens are config-only — nothing
  # listens on them in the VM — so `provides` covers everything assertable.
  flake.featureTests.localsend = {};
}
