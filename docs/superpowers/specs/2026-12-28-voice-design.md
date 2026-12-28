# Voice: talk to Claude with "hej Claude"

Status: waiting for Wiktor's approval. Feature name: `voice`. Host: `desktopNixos`.

## Intent

Wiktor wants to talk to Claude without any coding tool open: wake it by voice,
talk, dismiss it, and have it ready for the next "hej Claude". It must work from
another room while he wears the headset, so nothing may need the screen.

## Goals

- "Hej Claude" starts a conversation; no window, key or IDE is involved.
- Claude answers aloud in Polish and then listens again without the wake phrase.
- "Dzięki, to wszystko" (or 30 s of silence) ends it and returns to waiting.
- It is the real Claude Code, with his account, instructions and tools.

## Non-goals

- Room microphones and speakers; the laptop, the VPS and the phone.
- Steering existing T3 Code threads by voice.
- Another main agent than Claude Code.

## Anti-goals

- It wakes up on its own during a call, a film or a game.
- It changes something because it misheard.
- It slows down games or fills the RAM.

## Approaches

1. **Own small user service; Parakeet spots the phrase (chosen by Wiktor).** No
   training, and pronunciations are a list of words. It has to transcribe all
   speech that reaches the microphone.
2. **The same with a trained wake-word model.** Lighter while waiting, but the
   training needs a LiveKit Cloud account and a strong GPU. Possible later, as a
   replacement of one part, if 1 wakes wrongly.
3. **VoiceMode (MCP server).** Least code, but it extends a Claude Code session
   that is already open. We found no wake phrase in its description.

## Behaviour

| State | Listens for | Leaves when |
| --- | --- | --- |
| waiting | the wake phrase only | heard → sound "listening" |
| listening | a question; it ends after about 1.2 s of silence | question → sound "thinking"; closing phrase or 30 s of silence → sound "off", waiting |
| thinking | "stop", closing phrase | first sentence is ready → speaking |
| speaking | "stop", closing phrase, the user cutting in | done, "stop" or cut in → listening |
| confirming | "tak"; anything else, or 15 s of silence, means no | → thinking |

- "Hej Claude, co mam dziś na liście?" in one breath works: the rest of the
  sentence is the first question.
- Wake phrase: "hej"/"hey" followed by a spelling of Claude (claude, klod, klaud,
  cloud, …), at the start of what was said. The list is a setting.
- Every wake goes on with the same conversation until the computer is started again.
  "Wróć do poprzedniej" resumes the one before that. (Changed later the same day;
  at first every wake started a new one.)
- Answers are short and written for the ear: no Markdown, code or links.
- Speech starts with the first finished sentence, not the whole answer.
- When something fails (no network, usage limit), it says so in one sentence.
- `voice on|off|status` and an entry in the menu turn it off for calls and games.

## Parts

One Python user service, `voice.service`. Each part can be tested alone:

- **audio**: records from and plays to the default PipeWire devices, and follows
  them when the headset is switched off and on.
- **ears**: voice detection plus Parakeet v3 through `sherpa-onnx` (in nixpkgs).
  It runs on the CPU, so games keep the GPU.
- **conversation**: the state table above; no audio or network code in it.
- **claude**: the Claude Agent SDK for Python (`claude-agent-sdk`, in nixpkgs),
  which gives streamed text, interruption and a callback for permissions.
- **mouth**: Supertonic 3 through the same `sherpa-onnx`, or Piper. Wiktor picks
  from samples.

The Parakeet files that Handy left on disk do not fit: `sherpa-onnx` rejects them
(`'vocab_size' does not exist in the metadata`). It needs its own export, pinned
with `fetchurl` like Handy's model.

## Permissions

Changed the same day: the user chose to be asked about nothing, so everything
runs at once. What follows holds only with `VOICE_ASK=1`.

A gate sees every tool call. It must not rely on `settings.json`, whose allow
rules could let a call through without asking.

- **Free:** reading and searching files, web search, read-only `td` commands.
- **Asks aloud:** everything else, including opening a web address, other shell
  commands, edits and all connectors. It says what it wants to do; only "tak" allows it.
- **Refused:** secrets, such as `~/.ssh`, tokens and SOPS files.

## Privacy

Speech recognition and speech synthesis are local. Before the wake phrase nothing
is written to disk, logged or sent. After it, the text of the conversation goes to
Claude and into its usual session history. Audio is never saved.

## Done means

| What | Target |
| --- | --- |
| "hej Claude" recognised, in the headset | at least 18 of 20 |
| false wakes in 1 h of Polish speech | at most 1 |
| end of the phrase → "listening" sound | under 1 s |
| end of a simple question → first spoken word | under 4 s |
| processor while nobody speaks | under 2 % of one core |
| memory of the service | under 1.5 GB |
| headset off and on again | works without a restart |
| 3 conversations in a row from another room | work without the screen |

These are targets, not measurements. If memory or delay misses, first unload what
is idle or try the GPU, and bring the numbers to Wiktor.

## Tests

- Unit tests: the state table, phrase matching and the permission gate, with fakes.
- Recorded test sentences through the real ears: wake, near misses, "tak"/"nie".
- Feature test: the service starts and survives a machine without a microphone.
- Live on the desktop: the table above, with Wiktor speaking.

## Order of work

1. Voice samples, and delay and memory of the ears. A bad result stops here.
2. Waiting → wake → sound → waiting, tested against false wakes.
3. Conversation with Claude, spoken answers, dismissal.
4. Permission gate and "stop".
5. Nix feature, tests, notes, menu entry, pull request.

Until step 4 is done, Claude has only the free tools.

## Calls made for Wiktor

- Model: Sonnet, for speed; a setting.
- Conversations start in `~/Projects/second-brain`, his home repo, or in `$HOME`
  if that is missing.
- The service starts at login and is on by default.

## Left to the builder

Sounds, exact wording of the voice instructions, voice-detection thresholds, file
layout inside `modules/features/apps/voice/`.
