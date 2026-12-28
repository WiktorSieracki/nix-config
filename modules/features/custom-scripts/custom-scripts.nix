{
  flake.modules.nixos."custom-scripts" = {pkgs, ...}: {
    environment.systemPackages = with pkgs; [
      (writeShellScriptBin "gitHttpsToSsh" (
        builtins.readFile ./gitHttpsToSsh.sh
      ))
      (writeShellScriptBin "pull" (builtins.readFile ./pull.sh))
      (writeShellScriptBin "resetnet" (builtins.readFile ./resetnet.sh))
    ];
  };

  # Convenience shell scripts packaged as system commands: gitHttpsToSsh,
  # pull, resetnet. Pure system feature with no user-level deps.
  flake.featureMeta."custom-scripts" = {
    requires = [];
    kind = "cli";
    provides.systemBins = ["gitHttpsToSsh" "pull" "resetnet"];
  };

  # feature test: `provides` finds the commands; check.sh runs `pull` against
  # local remotes that are slow, dead, ask for a passphrase or hang, and
  # `gitHttpsToSsh` on every shape of address.
  flake.featureTests."custom-scripts" = {
    extraNixosModules = [({pkgs, ...}: {environment.systemPackages = [pkgs.git];})];
    testScript = ''
      machine.succeed("bash ${./check.sh} >&2")
    '';
  };
}
