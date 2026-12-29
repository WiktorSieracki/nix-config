# host notes: laptopNixos

**2026-12-24** — The system felt slow. Measured on the charger (i5-1135G7), two rounds:

| Profile     | sysbench 1 thread | sysbench 8 threads | `nix eval` | 8× fish start |
| ----------- | ----------------- | ------------------ | ---------- | ------------- |
| power-saver | 1158 / 1177       | 5236 / 5261        | 365 / 423 ms | 914 / 1130 ms |
| balanced    | 3115 / 3127       | 12312 / 12334      | 144 / 144 ms | 360 / 356 ms  |
| performance | 3142 / 3142       | 12209 / 12136      | 150 / 154 ms | 353 / 358 ms  |

- power-profiles-daemon had `power-saver` saved in `/var/lib/power-profiles-daemon/state.ini`
  and restored it on every boot. `performance` gains nothing over `balanced` here.
- `vainfo` found no driver. Decoding 10 s of 1080p60 H.264 took 3.3 s of CPU time in
  software and 0.27 s with `intel-media-driver`.
- `nix-optimise` caught up at 09:18 and held the store lock; the home-manager activation of a
  switch waited 3 min 10 s for it.

All three are handled in `performance.nix`. Memory (11 GiB available, zram almost unused) and
the disk (`smartctl`: 6 % used) were not the cause.
