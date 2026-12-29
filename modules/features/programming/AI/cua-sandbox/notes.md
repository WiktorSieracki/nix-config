# cua-sandbox — notes

## 2026-12-18 — containers do not work on NixOS; VMs do

`cua sb create linux` with the container runtime (rootless Docker) fails with
`exec: "/usr/bin/sleep": no such file or directory`. Every container create
first starts `cua-runsc-helper` (image `cua-vmm/helper:1`): an empty image that
bind-mounts the host's `/usr` and `/` and runs the host's `/usr/bin/sleep`,
later `chroot /host ...`. It is the gVisor checkpoint/egress helper
(`libs/cua/crates/cua-vmm/src/container/snapshot.rs`) and assumes an FHS host.
`--runtime runc` does not skip it. Faking `/usr/bin/{sleep,chroot}` on the host
would be a hack, so the wrapper defaults to `default.kind = vm` instead.

The QEMU runtime needs `qemu-system-x86_64`, `qemu-img` and `pasta` (passt) on
PATH, which the wrapper adds, and `/dev/kvm`. `linux --tier slim --kind vm`
came up `ready` in ~2 min (disk image download included, ~1.2 GB in
`~/.cua/images`). Inside, an XFCE desktop: `cua do click/type/key/screenshot`
all worked, Polish characters included.

## 2026-12-18 — driving Blender in a sandbox (what bit)

Blender 4.0 from Ubuntu's apt runs in the slim VM on llvmpipe (OpenGL 4.5);
an Eevee F12 render of a subdivided Suzanne took ~5 s on 2 vCPUs. Blender
draws its own UI and exposes no AT-SPI tree, so it is screenshot + coordinate
work, which the VM allows and niri on the host does not.

- **Move the pointer before clicking.** A `cua do click` that warps straight
  onto a Blender button is often dropped (only the tooltip shows). Move to a
  point next to it, then onto it, then click: every click landed.
- **`cua do type` drops repeated letters.** `suzanne.png` arrived as
  `suzane.png`. Check typed text (or the resulting file name) and retype, or
  put such values in through `cua sb exec` / Blender's Python instead.

## 2026-12-18 — the MCP server is huge by default

`cua mcp` lists ~200 tools (cloud, Spaces, relay, volumes, threads). The
registered server passes `--permissions sandbox:all,computer:all`, which leaves
49. `computer_*` tools act on the sandbox selected with `--sandbox` or per call.

## 2026-12-18 — wrapper defaults

Telemetry is on by default upstream. `CUA_TELEMETRY=off` is the switch that
also makes `cua config get telemetry.enabled` read `off`; `DO_NOT_TRACK=1` and
`CUA_TELEMETRY_ENABLED=0` only flip `cua telemetry status`. `relay.spaces` and
`pool.auto` default to on (announce sandboxes to cua.ai's relay, keep warm VMs
in the background) and are forced off with `--set-default`, so a flag or
`~/.cua/config.toml` can still turn them back on.

The CLI version is pinned separately from the `cua` flake input (that input
only provides cua-driver and the skill): bump `version` and the hash together.

## 2026-12-25 — skill copy

The skill is linked through `agentSkillsLib.links`, which copies it into its own
small store path. Reasoning and measurements: `../cua-driver/notes.md`, same date.

## 2026-12-29 — 0.36.8

Same files in the tarball and the same libraries as 0.34.10. The breaking changes
of 0.35.0 and 0.36.0 are listed under `cua-driver`, which comes from the `cua`
flake input, not from this package.
