# blender — feature notes

2026-12-24: On demand on both hosts (see `modules/on-demand/notes.md`): the CUDA build is
the largest single program we have, about 5.5 GiB nothing else uses.

2026-10-04: Added as a per-user feature (wiktor on desktopNixos).

2026-11-22: GPU rendering. On hosts with the NVIDIA driver (`services.xserver.videoDrivers`
contains "nvidia") the feature installs `blender` from a nixpkgs instance with the global
`config.cudaSupport = true`. That exact derivation is prebuilt on the official CUDA cache
`cache.nixos-cuda.org` (substituter + key added in `nvidia.nix`), so nothing compiles.
`blender.override { cudaSupport = true; }` would produce a different hash and build from source.
Other hosts (laptop) keep the plain cached `pkgs.blender`.

Cycles device is a user preference (not Nix-managed): Preferences → System → Cycles Render
Devices → OptiX, RTX 4060 Ti ticked; per scene Render Properties → Device: GPU Compute.
Measured on the Suzanne 3-point-light scene, 1080×1350, 256 samples: CPU 17.9 s, OptiX 5.8 s.
