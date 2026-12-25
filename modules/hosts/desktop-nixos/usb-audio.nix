{
  # The onboard ALC4080 (MSI, 0db0:422d) is a USB sound card with 68 alternate
  # settings. The kernel activates and initialises each one while probing, which
  # keeps the driver busy for seconds at every boot. The same setup runs again
  # when a stream is opened, so skip it at probe time. The kernel already does
  # this for the sibling 0db0:a073 (commit 379ba557f555); drop this file once
  # 0db0:422d is in its quirk table too.
  flake.modules.nixos."hosts/desktopNixos".boot.extraModprobeConfig = ''
    options snd-usb-audio quirk_flags=0db0:422d:skip_iface_setup
  '';
}
