{
  # Video and audio files, for every account of the machine.
  flake.modules.nixos.media = {pkgs, ...}: {
    environment.systemPackages = [pkgs.vlc];
    xdg.mime.defaultApplications = {
      "video/mp4" = "vlc.desktop";
      "video/x-matroska" = "vlc.desktop";
      "video/webm" = "vlc.desktop";
    };
  };

  flake.featureMeta.media = {
    requires = ["desktop"];
    kind = "gui";
    provides = {
      systemBins = ["vlc"];
      files = ["/run/current-system/sw/share/applications/vlc.desktop"];
    };
  };

  flake.featureTests.media.testScript = ''
    machine.succeed("grep -qx 'video/mp4=vlc.desktop' /etc/xdg/mimeapps.list")
  '';
}
