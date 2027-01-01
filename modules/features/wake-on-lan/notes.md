# wake-on-lan — notes

## 2026-12-19 — setup on desktopNixos

- NIC: `enp12s0`, Realtek, driver `r8169`, MAC `d8:43:ae:49:ec:11`.
  `ethtool` reported `Supports Wake-on: pumbg`, `Wake-on: d` before this feature.
- BIOS (MSI): `ErP Ready` must be **Disabled** and "Resume by PCI-E device"
  **Enabled**, otherwise the NIC is unpowered in S5 and nothing can wake it.
  Not expressible in Nix.
- Relay: a powered-off host is not on the tailnet, and a magic packet is a LAN
  broadcast, so something always-on at home has to send it. That is the old
  Galaxy A71 (SM-A715F) on the charger, running Tailscale and Termux (sshd +
  `wakeonlan`), on the 2.4 GHz `PLAY_Swiatlowodowy_4337` SSID (the `_5G` guest
  SSID gives it no DHCP lease). Clients (S24, VPS, laptop) ssh to it over
  Tailscale.
- Why NetworkManager's `ethernet.wake-on-lan` and not a udev rule: some
  drivers clear WoL on every link up. QEMU's 8139cp does (verified: `wol g`
  set at udev `add` read back `Wake-on: d` once NM had brought the link up),
  so the first version of this feature, a udev `ethtool -s $name wol g` rule,
  never stuck in the test. NM re-applies its value on each activation.
- Why not `networking.interfaces.<n>.wakeOnLan`: its .link file matches
  `OriginalName=<n>`; see the comment in `wake-on-lan.nix`.
- Testing: QEMU's e1000, e1000e and igb have no WoL (`ethtool -s` exit 75);
  only `-device rtl8139` reports `Supports Wake-on: pumbg`.
- Termux on the relay: GitHub builds (termux-app v0.118.3, termux-boot
  v0.8.1) are debuggable, so `adb shell run-as com.termux …` can drive them
  without the UI. After the first `pkg install`, run a full
  `apt-get full-upgrade`, or sshd fails on a missing `libcrypto.so.4`; then
  `ssh-keygen -A`. Boot script: `~/.termux/boot/start-sshd`.
- Play Store on the A71 wanted a Google passkey re-verification; Tailscale was
  installed from the official APK (`pkgs.tailscale.com/stable/`, sha256
  checked) instead. Login via the in-app QR code, approved on the desktop.

## 2026-12-19 — relay (Galaxy A71) reference

- Termux home layout: `~/bin/wake` (sends `wol` 3× to 192.168.0.255 and
  255.255.255.255, UDP :40000), `~/www/cgi-bin/wake` (busybox httpd CGI behind
  `http://galaxy-a71:8080/cgi-bin/wake`), `~/.termux/boot/start-sshd`
  (`termux-wake-lock; sshd; busybox httpd -p 8080 -h ~/www`),
  `~/.ssh/authorized_keys`: personal key = shell, VPS key =
  `restrict,command=".../bin/wake"`.
- Restart the services by hand (from the desktop, phone on USB or over adb
  wifi): `adb shell run-as com.termux /data/data/com.termux/files/usr/bin/env
  -i HOME=/data/data/com.termux/files/home PATH=/data/data/com.termux/files/usr/bin
  LD_PRELOAD=/data/data/com.termux/files/usr/lib/libtermux-exec.so
  sh -c '~/.termux/boot/start-sshd'`. Never `pkill -f <pattern>` inside such a
  command line: the pattern matches the command itself and kills it.
- Tailscale runs as Always-on VPN (`settings put secure always_on_vpn_app
  com.tailscale.ipn`) and Termux/Termux:Boot/Tailscale are on the Doze
  whitelist (`dumpsys deviceidle whitelist +<pkg>`).
- Its Tailscale key must not run out, or the desktop cannot be woken from outside:
  key expiry is off for it in the admin console (`../tailscale/notes.md`).
- After a phone reboot with a screen-lock PIN, nothing app-level starts until
  the first unlock (credential-encrypted storage): Tailscale stays offline and
  Termux:Boot does not run (even after the unlock the boot script did not run;
  services had to be started by hand). The relay therefore has no screen lock
  (PIN removed 2026-12-19); after that a reboot brought Tailscale, sshd and
  httpd back on their own (verified within ~5 min, from the VPS over Tailscale).
- End-to-end test 2026-12-19 (BIOS: ErP Ready off, Resume by PCI-E on):
  desktop powered off at 16:02:12, woken at 16:02:40 by the S24 wake link —
  the full chain S24 → Tailscale → A71 → magic packet → S5 wake works.
