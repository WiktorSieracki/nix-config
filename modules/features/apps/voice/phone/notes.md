# voice-phone — feature notes

## 2027-01-02 — the phone while the desktop is off

The old Galaxy A71 (`modules/features/wake-on-lan/notes.md`) listens while the desktop is off, and
`vpsNixos` holds the conversation. While the desktop is on, the phone has no microphone
open and no model in memory. Design: `docs/superpowers/specs/2027-01-02-voice-phone-design.md`.

| Part | Where |
| --- | --- |
| is the desktop off, is the battery good | phone, `voice_phone.py run` |
| microphone, "hej Claude", speech to text | phone, `listen`: Parakeet, as on the desktop |
| conversation, Claude, text to speech | server, `voice/phone.py` |
| loudspeaker | phone |

- Before "hej Claude" nothing leaves the phone, and after it only text does. The sound
  of the answer comes back. Both go over Tailscale: the server listens on its tailnet
  address, port 8765, and answers only the address of `galaxy-a71`. The phone connects
  only to an address of the tailnet.
- Screen, windows, mouse, keyboard, drawing and the hidden desktop are not offered to
  Claude there (`brain.Session.tools`, `brain.ON_SERVER`). `bypassPermissions` holds as
  on the desktop, but the phone hears a whole room and not one headset.
- "Włącz komputer" runs `wake-desktop`.
- `voice off` on the server closes the microphone of the phone.
- The phone holds a copy of `phrases.py` and `tuning.py`: after a change of them run
  `nix run .#voice-phone-install` again. The server tells its state after every sentence,
  so a phone with older phrases does not go on sending.

## Measured before it was built

On the A71 (Termux, screen dozing) and for the cx23 in a VM with the same processor
model, memory and two cores. A test of one core ran 2.6 to 3.9 times slower on the real
server than in that VM, so the server's numbers are an estimate:

| | A71 | VPS |
| --- | --- | --- |
| is anybody speaking (Silero), all the time | 5 % of a small core | |
| Parakeet, 2.5 s of speech | 0.3 to 0.4 s | about 0.6 to 0.9 s |
| its memory | not measured | 0.8 to 1 GB of the 2.7 GB free |

So the ears are in the phone. Lighter ones do not hear a Polish "hej Claude". Synthetic
ones from seven voices, 84 near and 84 far, and 294 recordings of other phrases:

| | near | far | false |
| --- | --- | --- | --- |
| Parakeet v3 (used) | 41 | 22 | 0 |
| sherpa keyword spotter, gigaspeech, most sensitive | 51 | 12 | 25 |
| sherpa keyword spotter, zh-en, most sensitive | 49 | 3 | 19 |
| Parakeet redux | 43 | 3 | 1 |
| FastConformer with Polish, 110 M | 1 | 0 | 0 |

These voices are harder than a person; read the table only as a comparison.

## Android

Tried in an emulator with Android 13 and the Termux builds of the phone, not on the
phone itself:

- Termux has no right to the microphone of its own. Termux:API has one, and as both share
  a user id, Termux may then record through PulseAudio (`module-sles-source`). Going
  through `termux-microphone-record` is not needed.
- It goes on with the screen off.
- Android's documentation allows the microphone only to an app that was visible, and
  after a start by Termux:Boot `dumpsys activity` shows no such capability. The emulator
  gave sound anyway. Samsung may not, so `boot.sh` opens Termux's window, which needs
  "Appear on top". If there are only zeros for a minute, the listener opens it again.
- Android may kill helper processes of an app ("phantom processes"); hence the setting below.
- Killing only the listener left PulseAudio with the open microphone. It now runs in the
  listener's process group, ends without clients, and is cleared away before each start.

## Battery

Without the desktop the phone gets no power from its USB port. Idle it lost 2.3 % an
hour (2026-12-21); listening costs more, not measured. Below 30 % it stops listening, and
starts again at 40 % or on a cable, because a dead phone cannot turn the desktop on. A
wall charger removes the limit. The cable is no sign for "the desktop is on".

## Setting up the phone

Once, with the desktop on and the phone on its cable. The first three can be tapped as well.

1. Termux:API 0.54.1 from its GitHub releases, the same source as Termux, or Android
   refuses the signature:
   `gh release download v0.54.1 -R termux/termux-api -p '*.apk' && adb install termux-api-app_*.apk`
2. Its microphone: `adb shell pm grant com.termux.api android.permission.RECORD_AUDIO`
   (Settings → Apps → Termux:API → Permissions → Microphone → Allow).
3. "Appear on top" for Termux: `adb shell appops set --uid com.termux SYSTEM_ALERT_WINDOW allow`
   (Settings → Apps → Termux → Appear on top), and no killing of helpers:
   `adb shell settings put global settings_enable_monitor_phantom_procs false`.
4. Switch `vpsNixos`.
5. `nix run .#voice-phone-install` (about 700 MB). It records three seconds, says what it
   understood and plays them back. Set the media volume with the buttons.
6. Restart the phone and look with
   `ssh -p 8022 galaxy-a71 'cat voice-phone/state voice-phone/log'`: "the desktop is on".
7. Turn the desktop off. After about a minute say "hej Claude".
8. A wall charger for the phone, if the desktop stays off for longer than a day.

To take it off: kill the process in `~/voice-phone/lock`, then delete `~/voice-phone` and
`~/.termux/boot/voice-phone`.

Not tried yet: a real voice across the room, its own loudspeaker beside the microphone
("stop" may be lost while it speaks), and a night on the battery.
