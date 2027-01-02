{
  config,
  inputs,
  lib,
  ...
}: {
  imports = [inputs.flake-parts.flakeModules.modules];

  perSystem = {system, ...}: {
    _module.args.pkgs = import inputs.nixpkgs {
      inherit system;
      config.allowUnfree = true;
      # Here and not in a feature module: hosts and feature tests both use this
      # instance, and a test VM rejects `nixpkgs.overlays`.
      overlays = lib.attrValues config.flake.overlays;
    };
  };
}
