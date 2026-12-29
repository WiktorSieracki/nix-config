{
  # The desktop stays on and unlocked when left alone. A choice of this machine,
  # like autologin: a laptop has to turn its screen off and lock.
  flake.modules.nixos."hosts/desktopNixos".noctalia.keepAwake = true;
}
