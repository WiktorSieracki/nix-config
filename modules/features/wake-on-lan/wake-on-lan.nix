{
  # Lets the machine be powered on remotely with a magic packet. The packet
  # itself is sent by an always-home relay on the LAN (the old Galaxy A71 in
  # Termux, reached over Tailscale) — a powered-off host has no Tailscale, so
  # the relay must live on the same broadcast domain. See notes.md.
  #
  # NetworkManager's global default `ethernet.wake-on-lan = magic` instead of
  # a udev rule or `networking.interfaces.<n>.wakeOnLan`:
  # - some drivers reset WoL whenever the link comes up (QEMU's 8139cp does,
  #   see the test), so a value set once at device `add` is lost again when NM
  #   activates the connection; NM re-applies its value on every activation;
  # - the nixpkgs option writes a .link file matching `OriginalName=<n>`, the
  #   kernel name (eth0) rather than the predictable one, and would tie the
  #   feature to one host's interface name.
  # As a connection default it covers every ethernet profile, including NM's
  # auto-generated "Wired connection 1", and leaves wifi/veth/tun alone.
  #
  # The BIOS must still power the NIC in S5: on the desktop's MSI board,
  # ErP Ready = Disabled and "Resume by PCI-E device" = Enabled.
  flake.modules.nixos.wake-on-lan = {pkgs, ...}: {
    # 64 = NM_SETTING_WIRED_WAKE_ON_LAN_MAGIC
    networking.networkmanager.settings.connection."ethernet.wake-on-lan" = 64;
    environment.systemPackages = [pkgs.ethtool];
  };

  flake.featureMeta.wake-on-lan = {
    requires = [];
    kind = "config";
    provides.systemBins = ["ethtool"];
  };

  flake.featureTests.wake-on-lan = {
    # virtio-net (the test driver's NIC) has no Wake-on-LAN, and neither do
    # QEMU's e1000/e1000e/igb (ethtool -s … wol g fails with exit 75). The
    # emulated RTL8139 (driver 8139cp) reports `Supports Wake-on: pumbg` like
    # the desktop's real Realtek, so add one and check NetworkManager armed it.
    extraNixosModules = [
      {
        virtualisation.qemu.options = [
          "-netdev user,id=wol0"
          "-device rtl8139,netdev=wol0,mac=52:54:00:12:34:99"
        ];
      }
    ];
    testScript = ''
      iface = machine.succeed("grep -l 52:54:00:12:34:99 /sys/class/net/*/address").strip().split("/")[4]
      armed = f"ethtool {iface} | grep -qx '[[:space:]]*Wake-on: g'"
      machine.wait_until_succeeds(f"nmcli -t -f DEVICE,STATE device | grep -qx '{iface}:connected'")
      machine.wait_until_succeeds(armed, timeout=60)
      # 8139cp clears WoL on every link up; NM must arm it again on reactivation
      machine.succeed(f"nmcli device disconnect {iface}")
      machine.succeed(f"nmcli device connect {iface}")
      machine.wait_until_succeeds(armed, timeout=60)
    '';
  };
}
