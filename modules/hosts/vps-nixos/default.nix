{config, ...}: let
  spec = builtins.fromJSON (builtins.readFile ./features.json);
in {
  flake = {
    hostSpecs.vpsNixos = spec;
    machines.vpsNixos = {
      role = "a small cloud server without a screen that runs agents around the clock";
      memoryGiB = 4;
      threads = 2;
      facts = ["Do not build systems or large packages here, there is not enough memory. CI builds them and the desktop sends them over."];
    };
    nixosConfigurations.vpsNixos = config.flake.lib.mkSystems.linux "vpsNixos";
    modules.nixos."hosts/vpsNixos" = {
      imports = config.flake.lib.loadHost config spec;
    };
  };
}
