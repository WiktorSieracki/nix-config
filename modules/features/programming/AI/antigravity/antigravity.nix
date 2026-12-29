{inputs, ...}: {
  # Google's terminal agent. `agy` is what the package calls itself.
  flake.modules.nixos.antigravity = {pkgs, ...}: {
    environment.systemPackages = [
      inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.antigravity-cli
    ];
  };

  flake.featureMeta.antigravity = {
    requires = [];
    kind = "cli";
    provides.systemBins = ["agy"];
  };

  # feature test: fully covered by `provides` — no extra script needed.
  flake.featureTests.antigravity = {};
}
