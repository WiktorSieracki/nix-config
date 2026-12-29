# on demand — notes

2026-12-24 (#122). Our own stub instead of
[deferred-apps](https://github.com/WitteShadovv/deferred-apps): its release
(v0.3.0) shows no progress, and the version that does (v0.4.0) is not out.

## How it works

- The stub refers to the package's **recipe** (`.drv` closure, about 15 MiB per
  program, mostly shared), not its output. So `nh clean` cannot remove the
  recipe, and our own wrappers and unfree programs, which no cache has, are put
  together locally. No evaluation happens at start.
- The link `~/.local/state/on-demand/<feature>` is a GC root. Every start touches
  it; the user's `systemd-tmpfiles-clean.timer` drops links older than 30 days.
- A second start costs about 5 ms (measured with LMMS: 18 ms against 13 ms).

- A started program finds the real package first on `PATH`, so `latexmk` runs the
  real `pdflatex`, and commands without a stub are there as well.

## What is on demand, and what is not (2026-12-24, #123)

Large and rarely opened: Blender, LaTeX, Java, LibreOffice, Bruno, Zed, LMMS.
Tried for real before the change: `javac`, `gradle`, `libreoffice
--convert-to pdf` and `latexmk -pdf`, each from an empty state.

- **Modrinth is installed again** (2026-12-29): our build of it is in no binary
  cache, so after every version change it compiled locally, and only when
  somebody tried to start the game. Now it compiles during the system build.
- **Ollama stays installed**: it is a service, and it is in use.
- **The Android SDK stays installed**: the T3 Code server reads its files, not
  its commands, to see whether a phone can be connected.
- T3 Code, VS Code, Brave, Discord, Spotify and Bitwarden are used daily.
- With Java on demand there is no `JAVA_HOME`; tools find `java` on `PATH`.

## Limits

- **No stubs in images.** The `iso` and `vm` hosts, the sandbox and NixOS tests
  build a closure info of the whole system, and for every recipe in it Nix wants
  the *outputs* too, down to the bootstrap compiler
  (`error: path '…-expr-strcmp.patch' is not valid`). Ordinary hosts are not
  affected. That is why the mechanism test drives the runner directly, and why
  feature tests always install the real package.
- Until the first start, the program's extra files (man pages, MIME type
  definitions, thumbnailers) are missing, not only the program.
- A new `flake.lock` usually means a new download.
