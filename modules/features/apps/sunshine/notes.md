# feature notes: sunshine

*Last updated: 2026-12-24*

Streams the desktop to a Moonlight client: `moonlight` on the laptop.

## Pairing a device

1. On the client: `moonlight pair desktopnixos`; it shows a PIN.
2. On the desktop: <https://localhost:47990>, tab PIN. The page answers to this
   machine only; from elsewhere use `ssh -L 47990:localhost:47990 desktop`.
   The first visit asks for a login; it is stored in `~/.config/sunshine`.

- A correct PIN is sometimes refused ("Incorrect PIN"). Try again.
- Until the first device is paired the host changes its ID on every start.
  A client that remembers the old one says "Found unexpected PC": remove the
  host there and add it again.

## Who gets in

Every device in the tailnet reaches the ports, because Tailscale accepts all of
`tailscale0` before the NixOS firewall is asked. The gate is pairing: an
unpaired one gets 404 for the app list and 403 for the web page (tried from the
VPS). The LAN is closed.

## Why like this

- **Not TailRemote**: its browser viewer has no pointer lock, so a game's camera
  cannot turn freely.
- **CUDA build**: nixpkgs' default one found only `libx264` on the RTX 4060 Ti.
- **`capture = "wlr"`** works on niri without `CAP_SYS_ADMIN`. "Failed to gain
  CAP_SYS_ADMIN" in the log is harmless.

## Tried (2026-12-24, laptop in another network, over Tailscale)

1080p60 HEVC through NVENC, 60 fps, 24-28 ms network latency, no dropped frames,
1.8 ms on the host, 0.5 ms VAAPI decoding. Minecraft up to its title screen,
relative mouse motion and clicks, sound. The game survives the end of the stream
and the sound output returns to the desktop's own.

Testing Moonlight in a headless compositor: the seat needs a keyboard too.
Without one the window gets no focus and Moonlight never locks the pointer, so
clicks arrive and motion does not.
