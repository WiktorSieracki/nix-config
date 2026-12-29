{
  # Simple drawing and photo editing (Pinta).
  flake.modules.nixos.drawing = {pkgs, ...}: {
    environment.systemPackages = [pkgs.pinta];
  };

  flake.featureMeta.drawing = {
    requires = ["desktop"];
    kind = "gui";
    provides.systemBins = ["pinta"];
  };

  # feature test: fully covered by `provides` — no extra script needed.
  flake.featureTests.drawing = {};
}
