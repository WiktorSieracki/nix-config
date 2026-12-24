{
  flake.modules.nixos.bruno = {
    pkgs,
    onDemand,
    ...
  }: {
    environment.systemPackages = [
      (onDemand "bruno" (pkgs.symlinkJoin {
        name = "bruno-with-cli";
        paths = [pkgs.bruno pkgs.bruno-cli];
      }))
    ];
  };

  flake.featureMeta.bruno = {
    requires = ["desktop"];
    kind = "gui";
    provides.systemBins = ["bruno" "bru"];
    onDemand.entries = [
      {
        icon = {
          url = "https://raw.githubusercontent.com/usebruno/bruno/v4.4.0/packages/bruno-electron/resources/icons/png/256x256.png";
          name = "bruno.png";
          hash = "sha256-9A5Ynrsd8MQVPQZMVlWCDLWqEFFso21Fs7VKiLl/ZXg=";
        };
        desktopName = "Bruno";
        comment = "Opensource API Client for Exploring and Testing APIs";
        categories = ["Development"];
        startupWMClass = "Bruno";
      }
    ];
  };

  # feature test: fully covered by `provides` — no extra script needed.
  flake.featureTests.bruno = {};
}
