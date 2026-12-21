# mouse (G502) — feature notes

## 2026-06-26 — the g502 service blocks boot in a VM

**Symptom:** `g502-apply-buttons.service` (oneshot, `wantedBy=multi-user.target`)
polls for the physical mouse 30×2s — in a VM it blocks `multi-user.target` for ~60s.

**Fix:** the feature test disables that service (`lib.mkForce false` in
`extraNixosModules`). It tests what's real and hardware-independent: the
`mic-mute-toggle`, `deafen-toggle`, `g502-apply-buttons` scripts on PATH and the
`ratbagd.service` unit. The button remap itself is runtimeUntestable (no mouse in
the VM).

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
