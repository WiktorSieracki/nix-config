# voice — feature notes

"Hej Claude" wakes it, "dzięki, Claude" or 30 s of silence ends it, "stop"
cuts an answer. One conversation lasts until the computer is started again; "wróć
do poprzedniej" resumes the one before that. `voice on|off|toggle|status`, also in
the menu. Off really lets go of the microphone.
Design: `docs/superpowers/specs/2026-12-28-voice-design.md`.

## 2026-12-28 — it asks for no consent

Wiktor's decision, with the risk named: a misheard sentence may delete files or
send a mail for good. Sessions run with `bypassPermissions`, secret files are
readable too, and Claude is told not to ask. The hook stays for one thing: after
"stop" no further tool call starts. `VOICE_ASK=1` in the service's environment
brings back the gate described below, which is still tested.

## 2026-12-28 — screenshots and the model

Two tools inside the service (`brain.Session.tools`, `screen.py`):

- `screenshot` takes the monitor in use or all of them, and saves a PNG only when
  asked to. The service starts before niri, so `WAYLAND_DISPLAY` and `NIRI_SOCKET`
  are read from the user manager each time.
- Symptom: the session dies with `CLIJSONDecodeError` after a picture.
  Cause: the SDK reads at most 1 MiB per message; a PNG of a game is larger.
  Fix: Claude gets a JPEG, and `max_buffer_size` is 32 MiB.
- `use_model` is kept in `~/.local/state/voice/model` for later conversations. One
  that no longer exists is skipped and Sonnet answers. Claude Code 2.1.353 does
  not list `claude-opus-5-6` and logs `unrecognized_model`, but runs it.

## 2026-12-28 — the gate (only with `VOICE_ASK=1`)

`~/.claude/settings.json` has `defaultMode = bypassPermissions`. With the
gate on, a conversation must not inherit that, so `gate.py` runs as a `PreToolUse` hook,
which decides before any permission rule: with bypass on, a denied `touch` made
no file. The settings are also not loaded (`setting_sources = ["project"]`),
which leaves out the user's hooks and plugins. `~/.claude/CLAUDE.md` is passed
along by hand.

## 2026-12-28 — what Parakeet makes of short words

Measured on a recording of Wiktor in the Arctis 7 and on synthetic voices:

- "Hej Claude" becomes Hey Cloud, Hei Clauda, Хей Клод, Hej Klot, Hej Kloc.
- "Tak" becomes Так, Tac, Tack, Tuck.
- **"Nie" becomes Yeah, Ja, Nine, Нє.** None of these may ever count as a yes.

Symptom: "stop" and a lone "tak" are not heard at all.
Cause: Silero's `min_speech_duration` of 0.25 s drops them.
Fix: 0.05 s, with the threshold at 0.35 instead of 0.5. Wiktor's "tak" and "stop",
30 times each at different offsets, at full volume and at 30 %:

| threshold, shortest | tak | stop | pieces in 61 s of room noise |
| --- | --- | --- | --- |
| 0.5, 0.1 s | 20 of 60 | 28 of 60 | 0 |
| 0.5, 0.05 s | 55 of 60 | 60 of 60 | 0 |
| 0.35, 0.05 s | 60 of 60 | 60 of 60 | 0 |

Symptom: "top" for "stop", "ey" for "hey".
Cause: the detector starts a piece after the first consonant.
Fix: 0.25 s of sound from before it (`ears.LEAD_SECONDS`), and half a second of
silence around it.

## 2026-12-28 — what the gate leaves to a spoken yes

From an independent review. Each has a test, so read it before loosening a rule:

- An exception in a `PreToolUse` hook counts as "no opinion", and Claude Code's
  own rules decide. Everything in the hook has to end in a no.
- `td stats vacation --on` and `td stats goals` change Todoist.
- A skill can run a command while it loads (`allowed-tools` and a `!` line).
- `Grep` reads a `.env` inside an innocent folder, so a search asks when any file
  below has a secret name. `Read` is free only under `~/Projects` and this repo.
- `Grep` and `Glob` exist only when they are named in `tools`.

## 2026-12-28 — threads in T3 Code

With the gate on, looking at threads is free; starting one or writing to one asks, and the question
is made from the command itself ("uruchomić wątek w projekcie nix-config: …").
**A thread runs without the spoken gate**, so one "tak" covers all it does; that
is why its task is read aloud up to 600 characters. Any form of the command the
gate does not know is read as it is. `t3 thread list --json` is too long for one
tool result, and Claude then asks to read a file; the plain list fits.

## 2026-12-28 — the widget in the bar

- `noctalia-plugin/` is a noctalia plugin that stays connected to `voice.sock`
  with the command `watch`: one line of JSON with everything, then one per change.
  Nothing is polled. It may send `erase` on the same connection.
- The history is `~/.local/state/voice/history.jsonl`, mode 0600, the newest 200
  entries. It never leaves the computer by itself; the conversation with Claude
  does, as before. `plugin:voice getStatus` gives numbers only, no words.
- Its first line is the boot id. After a start of the computer the panel is empty,
  like the conversation, and the old file becomes `history-before.jsonl` until the
  start after that. Until 2026-12-30 only the session was new and the panel still
  showed the old entries, which looked like the old conversation. The feature test
  restarts the service and then the whole machine.
- A quickshell `Socket` that failed to connect once ignores `connected = true`
  from then on. The plugin makes a new one for every try, or it would miss a
  service that starts after the bar.
- noctalia reads its settings and plugins at start only. After a change of the
  plugin restart it, by PID.
- With an empty cache noctalia covers one monitor with its "Privacy Update"
  window. `voice-bar` writes `lastSeenVersion` into `shell-state.json` for that.
- `voice-bar` finds the widgets by comparing pictures. Look only at the right end
  of the bar: the workspace pill changes its colour with the mouse.

## 2026-12-28 — typing in the panel

- The panel sends `write "<JSON string>"` on its `watch` connection. In
  `conversation.py` this is a turn of its own kind (`silent`): same session, no
  sound, and afterwards the state from before (`rest`): waiting, off or listening.
  Typing never wakes the assistant and never switches the microphone on.
- Something typed while a question is heard, answered or read waits for its turn.
  Typed "stop" stops what runs; with the microphone off there is no other way.
- Claude sees `[Typed]` in front of the message. Such an answer keeps its lines,
  paths and links, which are cut out of a spoken one.
- With the assistant at rest each typed message connects anew to the last session.
- Pictures of the open panel differ by the cursor that blinks in the field.

## 2026-12-28 — drawing on the screen

`draw` shows a box, circle, arrow, underline, freehand line or label on top of the
user's windows; `erase` takes it away sooner. `draw.py` starts one small quickshell
per monitor (`drawing.qml`), a layer-shell surface on the overlay layer.

- Why quickshell: noctalia already brings Qt, so it adds four small packages, and
  text and curves come for free. A drawing shows after 0.14 s.
- It is a process of its own, not a noctalia plugin: noctalia runs since login and
  would keep the old code after a rebuild, and a fault here cannot take the bar down.
- Not in the way: an empty input region (`mask: Region {}`) lets clicks through and
  `keyboardFocus: None` leaves the focus. The overlay layer is above fullscreen
  windows too.
- Positions are pixels of the screenshot, passed on as shares of the monitor, so
  scale and rotation do not matter.
- The timer is in the QML: it goes away also when the conversation has ended. A
  restart of the service takes it along. 2 to 300 seconds.
- A drawing is on the next screenshot too. That is how Claude checks that it hit.

The check `voice-drawing` draws on a scaled and a rotated monitor in a hidden sway:
right place, clicks reach the window below, focus stays, gone on time. Under niri the
same was tried in a hidden nested niri. On desktopNixos, by simulated voice, Claude
marked the clock on both monitors.

## 2026-12-28 — working beside the user

Claude must not take the mouse, the keyboard or the focus. What was looked at:

| Way | Verdict |
| --- | --- |
| a second seat in niri | niri 26.04 has exactly one; no second cursor without patching it |
| AT-SPI (`windows.py`) | used: the program itself does what its button does |
| a hidden desktop (`agent-workspace-linux`) | used for what does not need the user's windows |
| the browser's debugging port | not used: any program of the user could then steer the browser |
| `cua-driver` | not used: some of its calls fall back to the real mouse without saying so |

`windows`, `window_read` and `window_act` talk to the accessibility bus only, so
they cannot reach the mouse. `mouse` and `keyboard` stay for the rest and refuse
without `user_agreed`. The check `voice-windows` presses and types in one window on
a hidden sway while the user's window has the mouse: it gets no event, keeps the
focus, and its half of the screen, cursor included, stays the same to the pixel.

- Electron shows its contents only with `--force-renderer-accessibility`; T3 Code
  has it. `=basic` is not enough: presses report success and do nothing.
- Electron offers no way to fill in a field (`EditableText` is missing). Firefox and
  GTK do. In T3 Code a message goes through `t3 thread send`.
- What opens only on hover does not open this way.
- Spotify, Minecraft and Modrinth show nothing on the bus.
- `GetActions` returns translated or empty names; `GetName` has the real ones.
  Firefox gives nearly every box a "click", so boxes without a name are left out.
- An element that has changed since it was read is not pressed. Passwords are never
  read out of their field.
- niri focuses a window that opens. If a press opened one, the user's window gets
  the focus back; for a moment it is gone.

Tried on desktopNixos with a simulated voice: "press the button, type into the
field, tick the box" in a Firefox behind the user's window took 8 s to the answer,
and niri reported no focus change to it.

## 2026-12-28 — mouse and keyboard

`mouse` and `keyboard` beside `screenshot`: `pointer.py` (zwlr_virtual_pointer_v1)
and `wtype`. Not `cua-driver`: it refuses clicks at a position while two monitors
are on. The check `voice-hands` clicks on a scaled and a rotated monitor in a
hidden sway.

- Positions are pixels of the picture Claude got, turned into a share of the whole
  desktop. Binding the pointer to one monitor fails on a rotated one: the
  compositor turns the position with the panel.
- Pictures stay below 1.17 megapixels. A larger one is shrunk on the way, and the
  positions Claude reads from it are off.
- Niri's own shortcuts do not hear a virtual keyboard. Claude uses `niri msg
  action`, for which the session gets `NIRI_SOCKET`.
- Symptom: clicking a bar in T3 Code's Usage shows no details. Cause: they open on
  hover and a click closes them again when the mouse already rested there. The
  instructions say to click once more.
- Seen once: Claude moved the user's Spotify window out of its way. The
  instructions now forbid that.
- Buttons that spend, send or delete are left alone unless asked for by name. That
  is an instruction, not a lock.

Tried on desktopNixos with a simulated voice: "open Usage in T3 Code, click the
Claude bar, read the banked reset, do not use it" took about 40 s from the end of
the request to the end of the answer.

## 2026-12-28 — one conversation per start of the computer

A wake goes on with the last session as long as `/proc/sys/kernel/random/boot_id`
is the same; the first wake after a start opens a new one. `Memory` in `brain.py`
keeps `last-session`: boot id, session, and the last session of the start before,
which "wróć do poprzedniej" resumes.

- The session is noted at its first message, not at the end of the answer, so
  leaving in the middle keeps it.
- Claude Code fails to connect with "No conversation found" when a session is gone.
  A new one is started without a word; any other failure to connect does the same
  the second time, or the assistant would be mute until the next start.
- Suspend does not change the boot id. A long day makes a long conversation: Claude
  Code compacts it by itself, but each answer uses more of the limit.
- `VOICE_BOOT_ID` names another file for tests. Tried with real Claude: a name told
  at one wake was known at the next and after a restart of the service, and not
  known after a new boot id.

## 2026-12-28 — cutting in

Speak while it reads an answer: it falls silent after 0.7 s of speech, and what
was said becomes the next question. Claude is told which sentence it was at.

- A nod, a cough or a hum does not cut in. If it fell silent for one, it says
  the sentence again. "Mhm" has no spelling: hummed, Parakeet writes Uh-huh, Mm,
  Oh, Uh oh, so `conversation.HUM` goes by the shape of the word.
- "Nie" sometimes comes out as "Yeah", which counts as a nod. "Stop" is sure.
- A question about consent is not cut: only yes, no, "stop" and the goodbye count.
- On speakers it hears itself. After the first echo it no longer falls silent at
  the sound of speech, only once the text is known, until the conversation ends.

## 2026-12-28 — pinning

- `sherpa-onnx` needs its own export of Parakeet. The files of old Handy fail
  with `'vocab_size' does not exist in the metadata`.
- nixpkgs' `sherpa-onnx` has no phonemizer, so it cannot read Piper voices;
  `piper-tts` does. The voice is `meski_wg_glos` from `WitoldG/polish_piper_models`,
  chosen by Wiktor. Its page names no licence, so do not publish it in the cache.

## 2026-12-28 — measured on desktopNixos

Simulated microphone, real models and real Claude (Sonnet):

| What | Result |
| --- | --- |
| end of "hej Claude" → listening | 0.5 s |
| end of a question → first spoken word | 2.7–2.9 s |
| "stop" → silence | 0.8 s |
| start of cutting in → silence | 1.0 s |
| no network → it says so | 7 s |
| processor while nobody speaks | 0.7 % of one core |
| memory of the service | 0.9 GB, 1.2 GB after use |

False wakes: none in 333 minutes of Polish audiobooks (LibriVox: Zapolska,
Reymont), measured with threshold 0.5.

## 2026-12-30 — the wake test failed on one CI runner

`test_wake_with_a_question` is the same sound on every run, but the models round
differently on another processor. With changes of that kind the sentence came out as
"Okej, Klot" in 4 of 24 tries, and no other spelling was safe either. The test now
says five spellings and wants two of them to wake.

## 2027-01-02 — saying goodbye

"Dzięki, Claude" alone ends the conversation: it says "Na razie!" and waits for the
next "hej Claude". So do "dzięki, to wszystko" and "do widzenia".

- Thanks count only with the name; Parakeet writes Claude, Claud, Klaud, Klaut,
  Klot, Clot, cloud, and "pa pa" as Papa. Wiktor's own "Dzięki i to wszystko" went
  to Claude as a question before.
- It ends after the same silence that ends a question, so "Dzięki, Claude… a teraz
  sprawdź pogodę" goes on. After an unsent order thanks are only polite.
- While it speaks, it cuts in. While it works in silence (see the remarks below), the work is finished and
  the answer read first: thanks often follow an order. "Dzięki, to wszystko" and
  "stop" end it at once.
- The goodbye is a fixed sentence. The session is closed before it is said.

## 2027-01-02 — remarks while it works

What the user says while Claude thinks or uses a tool goes into the running turn;
before, it was thrown away. Nothing is interrupted. A short tone means "heard".

Measured with Claude Code 2.1.358 and SDK 0.2.180:

- A message sent during a tool is read when that tool is done, in the same turn and
  with one result. So a remark waits for a long command.
- `priority: "now"` is quicker, but stops an answer that is being written, and moves
  a command to the background, whose result then comes outside of any turn. Not used.
- A message that comes while the last words are written starts a turn of its own, with
  a second result. `turn` waits for it, or every later answer would belong to the
  question before. `--replay-user-messages` tells when a remark was read.
- **An interrupt alone does not stop the work when a remark is waiting**: Claude Code
  goes on with the remark. It takes `cancel_queued`, which the SDK's `interrupt()`
  does not know, hence the private `_send_control_request`. A test fails when an update
  removes it.

Noise: hums, nods and single words are no remark ("Hej Claude, taniej" is). An answer
that is ready waits until the remark is over; a noise without an end holds it 10 s. What is said in the room by
others does reach Claude, who is told to leave it out.
