# "Hej Claude" through the phone while the desktop is off

## Why

The assistant lives on the desktop. When that is off, nobody listens. The old Galaxy A71
is always at home and the VPS always runs.

## Done means

- Desktop off: "hej Claude" in the room starts a conversation held by the VPS, heard and
  spoken by the phone.
- Desktop on: the phone holds no microphone and no model.
- Sound goes over Tailscale only. Nothing said before the wake phrase leaves the phone.
- On the VPS Claude gets no tool that needs the screen.
- The phone keeps enough battery to turn the desktop on.
- Tests cover both ends, and both together with the real models.

## Approaches

1. **The phone sends all sound, the VPS does the rest.** Least code on the phone. The VPS
   would give 1 GB of its 4 to speech recognition and answer later, and the whole room
   would be streamed out of the house.
2. **A keyword spotter on the phone, recognition on the VPS.** The usual split. The
   available spotters miss most Polish "hej Claude" (numbers in `modules/features/apps/voice/phone/notes.md`).
3. **Recognition on the phone, conversation on the VPS.** Chosen. The phone runs the same
   model as the desktop, in less time than the VPS would need, and sends text.

An Android app of our own instead of Termux was left out: it would need signing, updates
and a build, and Termux already runs there.

## Decisions

- "The desktop is off" means three missed pings in 30 s. One answer stops the listener.
- The line is one TCP connection with JSON lines. The tailnet address is the identity, so
  there is no secret to keep on the phone.
- One Claude session per time the desktop is off, like one per start on the desktop.
- Claude keeps `bypassPermissions`, as decided on 2026-12-28. `VOICE_ASK=1` brings the
  questions back.
- The phone is set up by `nix run .#voice-phone-install`. Android's permissions stay with
  the user.
