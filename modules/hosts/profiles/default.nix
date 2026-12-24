{
  config,
  lib,
  ...
}: let
  # Starting points for a new machine, as hosts of their own: they are built and
  # measured in CI (system-base, system-base-desktop), so the small system stays
  # small. A new machine copies one of the two specs into its own features.json
  # and adds its hardware.
  specs = {
    base = {
      system = ["@base"];
      users.wiktor = ["@base"];
    };
    base-desktop = {
      system = ["@base" "@base-desktop" "@catalogue"];
      users.wiktor = ["@base" "@base-desktop" "@catalogue"];
      onDemand = ["@catalogue"];
    };
  };
in {
  flake.hostSpecs = specs;
  # The goal for base-desktop was 6 GiB; niri with noctalia, Firefox and the
  # greeter alone measured 8.4 on 2026-12-24.
  flake.budgets = {
    base = 2.5;
    base-desktop = 9.0;
  };
  flake.nixosConfigurations = lib.mapAttrs (name: _: config.flake.lib.mkSystems.linux name) specs;
  flake.modules.nixos =
    lib.mapAttrs' (name: spec:
      lib.nameValuePair "hosts/${name}" {
        imports = config.flake.lib.loadHost config spec;

        # Just enough to be a complete system; the labels are the installer's.
        fileSystems = {
          "/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
          };
          "/boot" = {
            device = "/dev/disk/by-label/ESP";
            fsType = "vfat";
          };
        };
      })
    specs;
}
