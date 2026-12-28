{
  config,
  lib,
  ...
}: let
  # The VPS's own login key (public half). It opens GitHub and the wake-up relay,
  # never another host of this flake: the accounts there have passwordless sudo
  # and wiktor's personal key.
  vpsKey = "AAAAC3NzaC1lZDI1NTE5AAAAIFEFOi/lGuuGqQtCTfl/xjPtsDudlBSNCTmInpHlPLP4";

  otherHosts = lib.attrNames (removeAttrs config.flake.hostSpecs ["vpsNixos"]);

  # The files sshd reads on that host, one per account, as { name; path; }.
  keyFiles = host:
    lib.mapAttrsToList (name: file: {
      name = "${host}/${baseNameOf name}";
      path = file.source;
    }) (lib.filterAttrs (name: _: lib.hasPrefix "ssh/authorized_keys.d/" name)
      config.flake.nixosConfigurations.${host}.config.environment.etc);
in {
  perSystem = {pkgs, ...}: {
    checks.vps-isolation = let
      accepted = pkgs.linkFarm "authorized-keys" (lib.concatMap keyFiles otherHosts);
    in
      pkgs.runCommand "vps-isolation-ok" {} ''
        # Not vacuous: the laptop still lets the personal key in.
        grep -qF ${lib.escapeShellArg (lib.head config.flake.meta.users.wiktor.authorizedKeys)} \
          ${accepted}/laptopNixos/wiktor

        if grep -RF ${vpsKey} ${accepted}/; then
          echo "the VPS key must not open an account on another host" >&2
          exit 1
        fi
        (cd ${accepted} && find -L . -type f | sort) | tee $out
      '';
  };
}
