let
  # nixpkgs unpinned the build's Node (22 -> its default, 26), and there
  # electron-forge stops at "Finalizing package" without an error, so the app
  # is never written. Only the build uses this Node. See notes.md.
  package = pkgs: pkgs.affine.override {nodejs = pkgs.nodejs_22;};
in {
  flake.modules.nixos.affine = {pkgs, ...}: {
    environment.systemPackages = [(package pkgs)];
  };

  # Not nixpkgs' own build, so cache.nixos.org does not have it.
  flake.cachePackages.affine = package;

  flake.featureMeta.affine = {
    requires = ["desktop"];
    kind = "gui";
    provides.systemBins = ["affine"];
  };

  # feature test: fully covered by `provides` — no extra script needed.
  flake.featureTests.affine = {};
}
