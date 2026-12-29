# notes: core

*Last updated: 2026-12-25*

## Core dumps are capped at 4 GiB (2026-12-25)

systemd-coredump (262) writes the whole core to an uncompressed temporary file,
then compresses it and reads the trace from it. `MaxUse`/`KeepFree` only remove
old dumps afterwards. The temporary write stops at the larger of
`ProcessSizeMax` and `ExternalSizeMax`, 32 GiB each by default.

Electron and Chromium reserve about a terabyte of `PROT_NONE` address space.
Parts of it that were written once are dumped as zeros: an Electron app's crash
can write tens of GB, fill the disk and keep a few MB after compression. The
kernel writes those zeros into the pipe, so nothing on the way can skip them.

The price: a core above 4 GiB is truncated, and its trace is one frame without
a name (in the test program; such an Electron core gave no better trace under
the 32 GiB limit either). The dump of a truncated core misses the main thread's
stack.

Tried in a VM and rejected:

- `coredump_filter` without anonymous private memory (`0x32`): the trace goes
  with the stack.
- `kernel.core_sort_vma=1` (small mappings first): the stacks survive the cut,
  but elfutils can no longer name any frame, also the kernel's documentation
  says so.

The cap is per crash. Crashes processed at the same time each get their own.
