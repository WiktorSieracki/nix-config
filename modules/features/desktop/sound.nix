{
  flake.modules.nixos.desktop = {pkgs, ...}: {
    services.pulseaudio.enable = false;
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      wireplumber.enable = true;
    };
    # Text to speech (Firefox read aloud) without the 644 MiB of MBROLA voices;
    # espeak's own voices stay.
    services.speechd.package = pkgs.speechd.override {
      espeak = pkgs.espeak.override {mbrolaSupport = false;};
    };
  };
}
