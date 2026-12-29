{
  flake.modules.nixos.affine = {pkgs, ...}: {
    environment.systemPackages = [
      # nixpkgs unpinned the build's Node (22 -> its default, 26), and there
      # electron-forge stops at "Finalizing package" without an error, so the app
      # is never written. Only the build uses this Node. See notes.md.
      (pkgs.affine.override {nodejs = pkgs.nodejs_22;})
    ];
  };

  flake.featureMeta.affine = {
    requires = ["desktop"];
    kind = "gui";
    provides.systemBins = ["affine"];
  };

  # feature test: fully covered by `provides` — no extra script needed.
  flake.featureTests.affine = {};
}
