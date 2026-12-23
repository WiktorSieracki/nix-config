# feature notes: tailnet-devices

Noctalia bar plugin showing which Tailscale devices are online: one dot per
device in the bar (filled = online, ring = offline, moon = asleep), details in the panel.

## 2026-12-23 — replaces the community `tailscale` plugin

- Dropped on purpose: IP addresses in the list, Taildrop, the admin console and
  Disconnect buttons. Copy IP and SSH are in the menu a click on a device opens.
  Everything else is still in the `tailscale` CLI.
- The old plugin was installed from the noctalia store, not by this repo.
  Activation only sets `enabled: false`; its files stay in
  `~/.config/noctalia/plugins/tailscale`.
- **The status can lag.** `Online` is the control plane's view, and a phone that
  drops off the network without saying goodbye stays "online" for a while.
  The desktop is the exception: while tailscale calls it offline, the plugin
  pings it and believes the answer. After a resume its control connection can
  be dead for minutes (see `../../tailscale/notes.md`), and the panel offered
  Wake right after saying "The desktop is up".
- `Relay` in `tailscale status --json` is a peer's *home region*, set even when
  idle. It only says "via relay" when the peer is `Active` with no `CurAddr`.
- **Wake** needs the `wake-desktop` feature (laptop). The plugin looks the
  command up once, at noctalia startup, and hides the button when it is missing.
- After a rebuild restart noctalia: plugins and bar slots are read at startup.
  Driving the panel headlessly: see `../todoist/notes.md`.

## 2026-12-23 — shut down and battery

- **Shut down** (two clicks) runs `sudo systemd-run --on-active=1 systemctl
  poweroff` on the desktop over ssh. It shows only where `wake-desktop` exists
  (laptop), i.e. where the machine can be brought back. It does not ask the
  desktop's apps to save anything. Waking it depends on the A71 relay being up.
- **Battery** is read from the A71's sysfs over its Termux sshd, once a minute.
  "Charging" also requires a positive `current_now`, because the phone has
  claimed to be charging while draining. Protect battery caps it at 85%.
- **No battery for the S24**: Tailscale doesn't report it and the phone exposes
  no service to ask. It would need Termux with sshd on it, like the A71.

## 2026-12-23 — sleep

- **Sleep** suspends the desktop to RAM (`deep`) over ssh, with one click.
- **T3 Code blocks sleep while agents work**, by a logind `block` inhibitor. The
  button respects it and shows who is blocking. The command checks beforehand,
  because the suspend itself is scheduled and its failure would go unseen.
- **The moon means "put to sleep from this panel".** From outside, a sleeping
  machine looks exactly like a powered-off one, so the plugin remembers its own
  request (`desktopAsleep` in its settings.json) until the desktop answers a
  ping again. A desktop suspended any other way shows as offline; one that loses
  power while asleep keeps the moon until it is next up.
- Not tried end to end on the real machine (it was in use): neither the suspend
  from the panel nor waking from S3 by magic packet. The NIC does report
  `Wake-on: g` and its `power/wakeup` is enabled.
