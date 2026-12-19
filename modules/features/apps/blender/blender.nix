{inputs, ...}: {
  flake.modules.homeManager.blender = {
    pkgs,
    lib,
    osConfig,
    ...
  }: let
    # On hosts with the NVIDIA driver use a Blender built with CUDA/OptiX so
    # Cycles can render on the GPU. It must come from a nixpkgs instance with
    # the *global* `cudaSupport = true` (not `blender.override`): only that
    # exact derivation is prebuilt on cache.nixos-cuda.org (substituter added
    # in nvidia.nix), anything else compiles Blender + CUDA kernels locally.
    hasNvidia = builtins.elem "nvidia" (osConfig.services.xserver.videoDrivers or []);
    cudaPkgs = import inputs.nixpkgs {
      inherit (pkgs.stdenv.hostPlatform) system;
      config = {
        allowUnfree = true;
        cudaSupport = true;
      };
    };
  in {
    home.packages = [
      (
        if hasNvidia
        then cudaPkgs.blender
        else pkgs.blender
      )
    ];
  };

  flake.featureMeta.blender = {
    requires = ["desktop"];
    kind = "gui";
    provides.userBins = ["blender"];
  };

  # feature test: fully covered by `provides` — no extra script needed.
  flake.featureTests.blender = {};
}
