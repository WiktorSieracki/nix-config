{
  # What made this laptop feel slow, measured on 2026-12-24 (notes.md).
  flake.modules.nixos."hosts/laptopNixos" = {
    lib,
    pkgs,
    ...
  }: {
    # Intel Tiger Lake video decoding (VA-API). Without the driver every video
    # in Firefox is decoded on the CPU.
    hardware.graphics.extraPackages = [pkgs.intel-media-driver];

    # power-profiles-daemon remembers the last profile across reboots, so one
    # click on power-saver keeps the CPU near 1.3 GHz for good, also on the
    # charger. Leave power-saver at boot and whenever the charger is plugged
    # in. A profile picked by hand afterwards stays until the next plug-in.
    systemd.services.ac-power-profile = {
      description = "Leave the power-saver profile on AC power";
      wantedBy = ["multi-user.target"];
      wants = ["power-profiles-daemon.service"];
      after = ["power-profiles-daemon.service"];
      # Later rebuilds must not override a profile picked by hand.
      restartIfChanged = false;
      serviceConfig.Type = "oneshot";
      path = [pkgs.power-profiles-daemon];
      script = ''
        for supply in /sys/class/power_supply/*; do
          [ "$(cat "$supply/type")" = Mains ] || continue
          [ "$(cat "$supply/online")" = 1 ] || continue
          if [ "$(powerprofilesctl get)" = power-saver ]; then
            powerprofilesctl set balanced
          fi
        done
      '';
    };
    services.udev.extraRules = ''
      SUBSYSTEM=="power_supply", ATTR{type}=="Mains", ATTR{online}=="1", ACTION=="change", RUN+="${pkgs.systemd}/bin/systemctl start --no-block ac-power-profile.service"
    '';

    # The laptop sleeps at the default 03:45, so the daily run caught up in the
    # morning: minutes of disk reads, holding the lock home-manager waits for.
    nix.optimise.dates = lib.mkForce ["Wed 12:30"];
    systemd.services.nix-optimise.serviceConfig.CPUSchedulingPolicy = "idle";

    # Builds only take the CPU time the desktop leaves over.
    nix.daemonCPUSchedPolicy = "idle";
  };
}
