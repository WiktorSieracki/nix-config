{
  # Lets the VPS's agents (t3code, Claude Code) reach this laptop over the
  # tailnet. The VPS has its own identity (`wiktor@vpsNixos`, generated on the
  # box, see vps-nixos/notes.md) and never holds the personal key, so it can't
  # use the shared `flake.meta.users.wiktor.authorizedKeys`. Host-level on
  # purpose: adding it to meta would open every host to the VPS, not just this
  # one. Revoke by deleting this file if the VPS is ever compromised.
  flake.modules.nixos."hosts/laptopNixos" = {
    users.users.wiktor.openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFEFOi/lGuuGqQtCTfl/xjPtsDudlBSNCTmInpHlPLP4 wiktor@vpsNixos"
    ];
  };
}
