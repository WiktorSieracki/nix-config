# feature notes: charge-limit

**2027-01-01** — The laptop stops charging at 80 %. "Charge to 100 % once" in the
menu lifts that until it is unplugged or restarted. `charge-limit status` shows
both numbers.

**Not confirmed on the real laptop** (Dell Vostro 3500): it was offline when this
was written. `dell-laptop` in Linux 6.18 has the setting, for models whose
firmware offers it. To check, after a switch:

- `charge-limit status`. "No battery with a charge limit" means the model cannot
  do it from Linux. Then look for "Battery Charge Configuration" in the firmware
  setup, and remove this feature.
- Charge from below 70 %: it has to stop near 80 %. Once more after a suspend.

Dell keeps the thresholds only in the charging mode `Custom`, and accepts a start
of 50 to 95 and an end of 55 to 100. A full charge uses `Standard`, so a mode
picked in the firmware setup (such as `Adaptive`) is not brought back.

Idea: t3os (github.com/pingdotgg/t3os), which sets 80 % for good. A laptop that
travels needs the way out.
