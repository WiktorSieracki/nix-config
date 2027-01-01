{config, ...}: let
  spec = builtins.fromJSON (builtins.readFile ./features.json);
in {
  flake = {
    hostSpecs.laptopNixos = spec;
    machines.laptopNixos = {
      role = "the user's laptop: often on battery, asleep or offline";
      threads = 8;
      facts = ["Leave heavy builds to the desktop: it builds this system too and sends it over."];
    };
    nixosConfigurations.laptopNixos = config.flake.lib.mkSystems.linux "laptopNixos";
    modules.nixos."hosts/laptopNixos" = {
      imports = config.flake.lib.loadHost config spec;
    };
  };
}
