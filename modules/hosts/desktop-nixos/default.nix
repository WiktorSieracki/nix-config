{config, ...}: let
  spec = builtins.fromJSON (builtins.readFile ./features.json);
in {
  flake = {
    hostSpecs.desktopNixos = spec;
    machines.desktopNixos = {
      role = "the user's daily desktop: a person is working at it while you run";
      memoryGiB = 30;
      threads = 16;
      facts = [
        "Memory runs out before the CPU does. Build one thing at a time, and never run `nix flake check` on nix-config here: it takes all RAM. CI runs it."
      ];
    };
    nixosConfigurations.desktopNixos = config.flake.lib.mkSystems.linux "desktopNixos";
    modules.nixos."hosts/desktopNixos" = {
      imports = config.flake.lib.loadHost config spec;
    };
  };
}
