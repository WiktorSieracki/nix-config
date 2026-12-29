# handy — feature notes

2026-06-26: Added featureMeta + a feature test.

The feature uses `appimageTools.wrapType2` from a separately instantiated nixpkgs (not the perSystem `pkgs`) — this is a legacy pattern. The binary is `handy`.

Symptom: `handy --start-hidden --no-tray` launched via a niri bind may not work in a headless VM.
Cause: The AppImage needs a graphical environment (FUSE mount + Wayland/X11).
Fix: The feature test only checks the binary is on PATH (kind=gui), it does not start the process.

Symptom: The AppImage may need `fuse` or `fuse3` at runtime.
Cause: appimageTools.wrapType2 mounts the AppImage via FUSE.
Fix: Works on the real machine (nixos has fuse). Not tested in the headless VM.

## 2026-09-17 — an empty transcription usually means a dead microphone, not a broken handy

**Symptom:** `Mod+V` records, handy reports success, and nothing is typed. The
log (`~/.local/share/com.pais.handy/logs/handy.log`) shows the recording running
to completion and then:

```
Recording stopped and samples retrieved in 60.98ms, sample count: 0
Audio vector length: 0
Empty audio vector
Transcription completed in 33.46µs: ''
```

**Cause:** handy runs every frame through a Silero VAD (threshold 0.3, in
`managers/audio.rs`) and keeps only the frames it classifies as speech —
`audio_toolkit/audio/recorder.rs` drops `VadFrame::Noise` on the floor. So
`sample count: 0` is the VAD reporting *there was no speech in the signal*, not
a failure. Note the asymmetry: a **broken** VAD cannot produce this, because
`det.push_frame(samples).unwrap_or(VadFrame::Speech(samples))` treats an error
as speech and lets the whole recording through. Zero therefore means the VAD ran
fine and heard nothing.

The real cause was a wireless headset (SteelSeries Arctis 7) that was powered
off. Nothing in software shows this: ALSA and `wpctl` both report the source at
100% and unmuted, and PipeWire happily shows a live `alsa_capture.handy` stream
in state `running`, because the dongle keeps presenting the card regardless of
the headset. The Arctis also mutes its mic on the earcup, below anything the
host can observe.

**Fix / triage order.** `sample count` splits the problem in two, so read it
first:

- `sample count: 0` → the fault is *upstream* of handy. Check the microphone,
  the headset, and which source is the default. Handy and the model are fine.
- `sample count: <large>` but empty text → only now suspect handy or the model.

To measure the microphone directly, bypassing handy (peak well under
−50 dBFS across the whole window means no speech is arriving):

```
pw-record --target "$(wpctl status | ...)" --rate 16000 --channels 1 /tmp/mic.wav
```

For reference, a working handy recording in `recordings/` peaks around −7 dBFS;
a dead headset measured −59 dBFS.

This cannot be encoded in the feature test — the headless VM has no microphone,
which is why `kind = "gui"` only asserts the binaries are on PATH.

## 2026-09-17 — `Mod+V` needs handy in its own unit, and must wait for the signal handler

**Symptom:** pressing `Mod+V` when handy was not already running did nothing.
handy started, immediately died, and no recording happened. The previous bind was:

```
"Mod+V".spawn-sh = "pgrep -x handy || handy --start-hidden --no-tray; pkill -USR2 -x handy";
```

**Cause:** two independent defects, both invisible from the bind itself.

1. **niri tears down the scope.** Every niri bind runs in a transient systemd
   scope (`app-niri-<cmd>-<pid>.scope`) which systemd destroys as soon as the
   bound command exits. A handy started in the background belongs to that
   cgroup, so it is killed ~200 ms later, mid-startup. The journal shows it
   plainly:

   ```
   Started app-niri-handy\x2dtoggle-282213.scope.
   app-niri-handy-toggle-282213.scope: Consumed 401ms CPU time over 209ms wall clock time
   ```

   This is the same cgroup trap as running a rebuild from inside a terminal that
   the rebuild restarts: the fix is to hand the long-lived process to systemd.

2. **`pkill -USR2` raced the handler, and was too broad.** handy toggles
   recording on SIGUSR2, but until it installs the handler (~200 ms after a cold
   start) SIGUSR2 still has its default action — *terminate*. So the old bind's
   `pkill` immediately after spawning could kill handy rather than record.
   `pkill -x handy` also matches handy's short-lived helper processes, which
   never install a handler and therefore die from the signal.

**Fix:** `handy-toggle` (in `handy.nix`) does both jobs. It starts handy via
`systemd-run --user --unit=handy` so the process escapes the bind's scope, then
waits until a handy PID reports a SIGUSR2 handler before signalling that exact
PID. Readiness is read from the kernel rather than guessed:
`/proc/<pid>/status`'s `SigCgt` is a hex mask of caught signals, and bit 11
(0-indexed) is signal 12, SIGUSR2. Measured cold start: process visible at
116 ms, handler installed at 201 ms.

The wait is bounded by wall clock, not iteration count — each probe forks
`pgrep` and `awk`, so a 500-iteration loop with `sleep 0.02` actually ran ~23 s
against a stated 10 s ceiling.

Display variables are forwarded explicitly into the unit
(`--setenv=WAYLAND_DISPLAY=…`, `DISPLAY`, `XDG_RUNTIME_DIR`,
`XDG_SESSION_TYPE`). handy initialises GTK through XWayland, so **`DISPLAY` is
required** — without it the process aborts with
`Failed to initialize gtk backend!`. niri sets these for the processes it
spawns but does not carry them in its own `environ`, so they must be taken from
the bind's environment rather than reconstructed from niri's.

## 2026-10-27 — nixpkgs' handy 0.9.6 replaces the 0.7.6 AppImage

The feature now uses `pkgs.handy` (built from source, in cache.nixos.org)
instead of a hand-pinned AppImage from a second nixpkgs instance. Two things
changed for `handy-toggle`:

**Symptom:** with 0.9.6, `Mod+V` started handy but then reported "did not
become ready within 10 s".
**Cause:** nixpkgs wraps the binary (wrapGAppsHook), so the process is named
`.handy-wrapped` and `pgrep -x handy` never found it.
**Fix:** the PID comes from the unit (`systemctl --user show -p MainPID handy`),
not from the process name.

**Symptom:** a toggle sent right after a cold start did nothing.
**Cause:** handy 0.9 owns its D-Bus name (`com.pais.handy.SingleInstance`)
before its `TranscriptionCoordinator` exists; a toggle in that window is logged
as "TranscriptionCoordinator not initialized" and dropped. The SIGUSR2 handler
is registered right after the coordinator, so `SigCgt` bit 11 is still the
right readiness signal; the bus name is not.
**Fix:** wait for the SIGUSR2 bit, then `exec handy --toggle-transcription`
(the official way to toggle a running instance, also SIGUSR2-free).

Verified live on desktopNixos: cold start → first toggle starts recording
after ~0.6 s, second stops it; `handy --transcribe-file` on a 16 kHz espeak WAV
returned the sentence exactly ("Transcription completed in 0.87s for 3.64s of
audio"). The recording history DB migrates 3 → 4 on first start (no way back
to 0.7.6 without a backup of `~/.local/share/com.pais.handy/history.db`).

## 2026-10-27 — `Mod+V` opened handy's window; dictation produced nothing

Two unrelated causes surfaced together right after the 0.9.6 switch.

**Symptom 1:** the first `Mod+V` opened handy's main window (Models page)
instead of starting silently.
**Cause:** handy 0.9 (`src-tauri/src/lib.rs`, setup) shows the main window when
`--start-hidden` is set but no tray icon is available — "without a tray icon,
the dock is the only way back in". `handy-toggle` passed `--no-tray`, which
0.7.6 tolerated.
**Fix:** start with `--start-hidden` only. handy then sits in noctalia's tray
(StatusNotifierItem), which also shows the recording state. Verified: cold
start → 0 handy windows in `niri msg windows`.

**Symptom 2:** recordings of several seconds of speech ended with
`sample count: 0` (see the 2026-09-17 entry: the fault is upstream of handy).
**Cause:** the default source (Arctis 7 Chat) was muted at the ALSA level —
`amixer -c <card> sget Headset` showed the capture switch `[off]`, and
`wpctl status` marked the source `MUTED`. handy's PipeWire stream itself was
fine (`alsa_capture..handy-wrapped`, state running).
**Fix:** `wpctl set-mute @DEFAULT_AUDIO_SOURCE@ 0`. A 3 s `pw-record` of room
noise then peaked at −36 dBFS (a dead mic measures around −59 dBFS). Check
`wpctl get-volume @DEFAULT_AUDIO_SOURCE@` first whenever handy hears nothing.

## 2026-12-25 — Parakeet moved from the CPU to the GPU (Handy 0.10 dropped ONNX)

**Symptom:** since Handy 0.10.3 a start with `selected_model =
parakeet-tdt-0.6b-v3` opens "Your models need an update" instead of staying
hidden, and nothing can be dictated until the download there is done
(headless: `Model not found: parakeet-tdt-0.6b-v3`).
**Cause:** 0.10 removed the ONNX engine. `RETIRED_ONNX_MODELS` in
`src-tauri/src/managers/model.rs` names a GGUF replacement for each old model;
for ours it is the same Parakeet, which runs on Vulkan.
**Fix:** the GGUF (Q8_0, CC-BY-4.0, NVIDIA's model converted by
`handy-computer`) is a `fetchurl` linked into Handy's `models/` directory, where
Handy treats a catalog file as downloaded. `handy-toggle` runs
`handy-model-migration` before a cold start: it renames the selection only when
it is exactly the old id, and leaves `settings_store.json.before-gguf`. Handy
0.9.6 knows the new id too, so a rollback keeps working.

Url and hash are copied from Handy's `src-tauri/src/catalog/catalog.json`. If a
later Handy changes the file name there, change both here, or Handy will not
recognise the file.

Measured on desktopNixos (RTX 4060 Ti, `--transcribe-file`, 7–9 warm runs,
median ms, other jobs running on the machine):

| audio | ONNX on CPU, 0.9.6 | GGUF on GPU, 0.10.3 | GGUF, no GPU | Whisper small on GPU |
| ----- | ------------------ | ------------------- | ------------ | -------------------- |
| 2 s   | 485                | 22                  | 90           | 64                   |
| 8 s   | 2167               | 43                  | 313          | 121                  |
| 16 s  | 3691               | 67                  | 624          | 235                  |
| 60 s  | 16734              | 267                 | 2149         | 930                  |

Word error rate on 54 LibriVox clips (28 Polish, 26 English): ONNX 6.5 % / 3.0 %,
GGUF 4.8 % / 2.8 %, Whisper small 10.8 % / 3.7 %.

Good to know:

- The first dictation after a Handy or driver update takes 2–5 s: the driver
  compiles shaders and caches them in `~/.cache/nvidia`. Transcribing 16 s of
  silence once warms most of it, but not every audio length, so it is not done.
- The model needs about 0.8 GiB of free VRAM for 16 s of audio and 1 GiB for
  60 s. With less, Handy 0.10.3 reports "out of memory" and does **not** try the
  CPU; the recording stays in its history and can be retried there. The `handy`
  wrapper therefore sets `GGML_VK_ALLOW_SYSMEM_FALLBACK=1`: ggml puts what does
  not fit into RAM. Same text on 36 of 36 clips with 500 MiB free, no change
  with enough VRAM. Medians in ms (n=9):

  | free VRAM | 8 s | 16 s | 60 s |
  | --------- | --- | ---- | ---- |
  | plenty    | 37  | 55   | 234  |
  | 850 MiB   | 37  | 54   | 4060 |
  | 750 MiB   | 296 | 818  | 4059 |
  | 500 MiB   | 94  | 113  | 341  |
  | 300 MiB   | 94  | 113  | 340  |

  750 MiB is the slow case: the model just fits, the working memory does not.
- The old `models/parakeet-tdt-0.6b-v3-int8` stays on disk. Handy's Models page
  offers to delete it.
