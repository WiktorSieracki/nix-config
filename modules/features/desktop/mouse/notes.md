# mouse (G502) — feature notes

## 2026-06-26 — the g502 service blocks boot in a VM

**Symptom:** `g502-apply-buttons.service` (oneshot, `wantedBy=multi-user.target`)
polls for the physical mouse 30×2s — in a VM it blocks `multi-user.target` for ~60s.

**Fix:** the feature test disables that service (`lib.mkForce false` in
`extraNixosModules`). It tests what's real and hardware-independent: the
`mic-mute-toggle`, `deafen-toggle`, `g502-apply-buttons` scripts on PATH and the
`ratbagd.service` unit. The button remap itself is runtimeUntestable (no mouse in
the VM).

**Superseded on 2026-12-25** (below): the unit no longer runs without a mouse.

## 2026-12-21 — every ratbagctl write rewrites the whole mouse

**Symptom:** `g502-apply-buttons` spent ~11.5 s on every boot writing to the
mouse, well into the already running niri session.

**Cause:** libratbag 0.18 (`hidpp20_onboard_profiles_commit`) rewrites every
enabled profile to flash on each commit, even when nothing changed (~1.5 s),
and the script committed 7 times. It now reads first, writes nothing when the
mouse is already right, and otherwise stages with `--nocommit` and commits once.

**Active profile is off by one:** libratbag 0.18 writes the active profile as
`index + 1` but reads it back raw, so a fresh ratbagd reports profile 0 as
`Profile 1: (active)` (confirmed with a direct HID++ query, which returns 1 for
the first profile). The script expects that. If upstream fixes it, the script
will do one needless write per boot until the check is changed to `Profile 0`.

## 2026-12-25 — the mouse starts the unit, not the boot

**Symptom:** without the mouse the unit polled for 63 s on every boot, holding
back `multi-user.target`, `graphical.target` and what is ordered after them
(power-profiles-daemon). A `switch` that restarted it waited as long.

**Fix:** a udev rule on the mouse's hidraw node (HID name `0003:046D:C08B.*`)
starts it through `SYSTEMD_WANTS`, at boot and on every plug-in. No mouse, no run.

- `RemainAfterExit` keeps the unit active, so a `switch` that changes the script
  re-applies it; `StopWhenUnneeded` stops it when the device goes, so the next
  plug-in runs it again.
- The real mouse registers two HID devices (`….0001` mouse, `….0002` keyboard),
  a hidraw node each: 82 of 82 boots in the journal, always bus 3. Both want the
  unit; it runs once. The virtual mouse of the test (uhid) has the same shape,
  but no USB parent, so the rule matches the HID name.
- systemd merges a start into a run that is still going, so a mouse that is
  re-plugged meanwhile would be lost. The script notices (every plug-in gets a
  new HID number) and starts over.
- ratbagd 0.18 answers its first call only after it has probed what is plugged
  in (~0.5 s), so 5 tries are plenty.
- A mouse that stays plugged in through the first `switch` to this version is
  re-applied by that switch, but later ones reach it only after a reboot or
  re-plug. By hand: `g502-apply-buttons`.
