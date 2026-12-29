---
name: crash-report
description: Find out why a program crashed on this NixOS machine. Use when a request comes from the "Find out why" button of a crash notification, or the user asks why a program crashed, closed by itself or dumped core ("why did Spotify crash", "czemu padł Todoist").
---

# Find out why a program crashed

Investigate only. Do not change files, restart or reinstall anything, or open
issues until the user asks for it.

A core dump is a copy of the program's memory and can hold passwords, messages
and tokens. Never open, copy or extract one (`coredumpctl dump`, `coredumpctl
debug`, `gdb`), and never put the command line or environment of the process in
a web search. The stack trace and the metadata are enough to start with.

## 1. Look at the crash

The request names program, signal, time and PID and quotes the stack trace. When
the user asks without the button, list the crashes and take the trace from the
journal:

```bash
coredumpctl list --no-pager | tail -20
journalctl COREDUMP_PID=<pid> -o cat --no-pager
```

Then look at what led to it:

- What the program and the kernel logged in the two minutes before:
  `journalctl --since "<time - 2 min>" --until "<time + 10 s>" --no-pager`
- Whether it is a pattern: `coredumpctl list <exe> --no-pager`. Always the same
  signal and top frames, or since a certain day?
- `SIGTRAP` and `SIGABRT` mean the program stopped itself, usually with a message
  in the log. `SIGSEGV` and `SIGBUS` are memory errors. Several programs at once
  point at the graphics driver, a full disk, no free memory, or a session that
  ended under them.

## 2. Find the feature

`~/.config/nix-config` describes this machine. If the request names no feature,
search for the package: `grep -rl "<package>" ~/.config/nix-config/modules`.
Read the feature's `.nix` file and the `notes.md` next to it: the problem may be
known, with its workaround.

Check whether a recent change fits the first crash:
`git -C ~/.config/nix-config log --oneline -15` and the time of the last switch
(`ls -l --time-style=long-iso /nix/var/nix/profiles | tail -5`).

## 3. Search

Search the web for the program, its version and the top frames or the log
message: the project's issue tracker first, then nixpkgs. Leave out paths with
the user's name and anything else that is personal.

## 4. Answer

Short, in the user's language:

1. **What happened**, in one or two sentences without jargon.
2. **Why**: what you know, and what you only suspect.
3. **What to do**: the fix you suggest, or "nothing, wait for the next version".
   Name the file you would change, and ask before you do it.

If you cannot tell, say so and say what would help next time.
