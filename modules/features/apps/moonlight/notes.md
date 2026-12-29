# feature notes: moonlight

*Last updated: 2026-12-24*

"Minecraft (desktop)" in the launcher, or `minecraft-desktop` in a terminal. The
desktop has to be on (`wake-desktop`) and the device paired once, see
`../sunshine/notes.md`.

While streaming, with Ctrl+Alt+Shift held:

- `Q` leave the stream (the game keeps running on the desktop)
- `Z` release or capture the mouse and keyboard
- `S` statistics: frame rate, latency, dropped frames

20 Mbit/s is the picture's limit; the desktop's uplink measured about 48. On a weak
network pass a lower one: `minecraft-desktop --bitrate 8000`.
