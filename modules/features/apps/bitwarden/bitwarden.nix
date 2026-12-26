{
  flake.modules.nixos.bitwarden = {pkgs, ...}: {
    environment.systemPackages = with pkgs; [
      bitwarden-desktop
      bitwarden-cli
    ];
  };

  flake.featureMeta.bitwarden = {
    requires = ["desktop"];
    kind = "gui";
    # Desktop app ships as `bitwarden`; the CLI (`bitwarden-cli`) as `bw`.
    provides.systemBins = ["bitwarden" "bw"];
  };

  # feature test: "Unlock with system authentication" is offered only when polkit
  # knows Bitwarden's action, and it must ask for the user's own authentication.
  flake.featureTests.bitwarden.testScript = ''
    machine.succeed("pkaction --verbose --action-id com.bitwarden.Bitwarden.unlock | grep -E 'implicit active: +auth_self$'")
  '';
}
