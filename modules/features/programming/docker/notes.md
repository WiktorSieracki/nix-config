# feature notes — docker

## 2026-12-25 — no `hardware.graphics.enable32Bit`

It came with `virtualisation.docker.enableNvidia = true`, which asserts it, and outlived that option. Only rootful `enableNvidia` asserts it; rootless Docker and `hardware.nvidia-container-toolkit` (CDI) do not, and the desktop's generated CDI spec listed no 32-bit path. It cost over 1 GiB on the desktop (32-bit NVIDIA userspace, Mesa, LLVM) with no enabled program running 32-bit GL or Vulkan.

Trade-off: a 32-bit GL/Vulkan program started outside the config (`nix run nixpkgs#steam`, a 32-bit Wine) now has no GPU driver. `wineWow64Packages` is not affected: it runs 32-bit Windows programs on the 64-bit libraries. A feature that adds Steam gets the option from `programs.steam`; another 32-bit program sets it in its own feature.

`/run/opengl-driver-32` goes away at the next switch (tmpfiles `r`), the space only after the old generations are collected.

## 2026-12-25 — build cache kept below 36 GiB was never collected

Symptom: `docker buildx inspect` showed GC limits derived from the disk size (383 GB: reserved 36.32 GiB, max used 285 GiB, min free 71.71 GiB). The reserved amount is a floor, so each account's daemon could keep ~36 GiB of build cache on a nearly full disk.
Fix: `builder.gc.defaultReservedSpace` and `defaultMaxUsedSpace` = `10GB` (dockerd reads it as GiB). GC touches build cache only and runs at daemon start and after builds (at most once a minute).
Gotchas:
- The cap counts cache that no image shares (`docker buildx du`, "Private"), so "Total" can stay above it.
- Setting these drops the default `minFreeSpace`: the cap no longer depends on free disk space.
- Local build contexts, `RUN --mount=type=cache` and git checkouts unused for 48 h are trimmed to 13.8% of the reserved value (1.38 GiB, was 5 GiB).
- Builders made with `docker buildx create` run their own BuildKit and ignore daemon.json.
- Container logs (`json-file`, no `max-size`) were left alone: no containers or log data on the desktop when checked.

## 2026-12-25 — bridge MTU 1500 under a 65520 slirp4netns

Symptom: container -> host (by LAN IP) stuck near 1 Gbit/s.
Cause: rootlesskit starts slirp4netns with `--mtu=65520`, Docker bridges still default to 1500, and slirp4netns pays per packet.
Fix: `mtu` and `default-network-opts` in the daemon settings. Median of 6 at load ~15: default bridge 0.80 -> 9.1 Gbit/s up, 4.0 -> 9.0 down. Internet traffic is bound by the NIC and did not change.
Gotchas: networks that already exist keep their old MTU (`docker network rm` + recreate, e.g. `docker compose down && up`); the default bridge picks it up when the daemon restarts. A UDP app in a container that probes the path MTU sees 65520 and lets the host fragment.

## 2026-11-10 — the daemon also started in system accounts' sessions

Symptom: `docker.service: Failed with result 'exit-code'` / `start-limit-hit` in the journal under uid 175 (`sddm`) every time the greeter came up — 12 failed starts in two weeks on the desktop.
Cause: nixpkgs installs the unit as `wantedBy = default.target` for every user's systemd instance and only excludes root (`ConditionUser=!root`). The greeter's account gets an instance too, and a system account has no subuid range for rootlesskit.
Fix: `ConditionUser=!@system` on the unit. The feature test now runs the daemon for real (`provides.userUnits`, a container through it) and checks that a lingering system account skips the unit.

## 2026-06-26

> **[2026-11-10]** The first entry below is superseded: the daemon is tested
> through `provides.userUnits`, which lets the test account linger so its
> systemd instance exists without a login.

Symptom: `virtualisation.docker.rootless` installs the daemon as a systemd *user* service, not a system service. `machine.wait_for_unit("docker.service")` in nixosTest fails because there's no user session.
Cause: Rootless Docker runs in the user's context (`systemctl --user`). nixosTest doesn't start a user session automatically.
Fix: The feature test is limited to `docker --version` (the CLI is available system-wide). If a daemon test is needed in the future, add a machine with autologin and check `su - <user> -c 'systemctl --user status docker.service'` after login.

Symptom: `hardware.graphics.enable32Bit = true` causes 32-bit Mesa libraries to build in nixosTest (unnecessary, slow).
Cause: The option exists for NVIDIA/gaming support, it's not required by the docker CLI.
Fix: The feature test overrides that option with `lib.mkForce false` via `extraNixosModules`. (Superseded 2026-12-25: the option is gone, see above.)
