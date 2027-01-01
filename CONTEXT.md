# nix-config

Glossary of this NixOS configuration's terms. Not a spec or a log of
implementation decisions — just a way to keep the language consistent.

## Language

**Host**:
A named machine configuration in `flake.nixosConfigurations.*`, assembled from
**system features** (the `system` section) and **user features** enabled per
account (the `users.<login>` section). Real machines (`desktopNixos`,
`laptopNixos`) depend on their `hardware-configuration.nix` and SOPS secrets.
_Avoid_: machine, target, profile.

**System feature**:
A **feature** that is a property of the machine (hardware, network, services —
`nvidia`, `ssh-server`, `tailscale`). A **Host** enables it once, in the
`system` section; it belongs to no account.
_Avoid_: global feature.

**User feature**:
A **feature** that is part of a specific account's environment (`git`, `fish`,
`vscode`, apps). A **Host** enables it per user in `users.<login>`; the same
feature may have several users, but its content knows only one *abstract* user —
identity is injected from the outside.
_Avoid_: user module, profile feature.

**Feature**:
A reusable module in `modules/features/*`, usually defining a NixOS part and a
home-manager part under the same name. A **Host** enables **features** by name.
A feature is *self-sufficient*: it declares its dependencies explicitly and has
no **functional** coupling to neighbouring files (helper .sh/.json live in its
store path, not imported from outside the module). The layout is
**folder-per-feature** (`git/{git.nix, notes.md}`); documentation alongside it
(**feature notes**) is allowed — it is not a functional dependency, since the
feature works without it.
_Avoid_: module (too general — a `feature` is specifically this pattern),
package (confusing with an nixpkgs package — here the unit is a `feature`).

**Identity** (`meta.users`):
The canonical registry of accounts in `flake.meta.users.<login>`: full name,
groups, shell, addresses. An account exists on a **Host** ⇔ its login is a key
of that host's `users` section — the loader creates it, not a feature. A **user
feature** receives its identity injected and never hardcodes a login.
_Avoid_: user feature (the old `wiktor` feature), account config.

**Kind** (of a feature):
A machine-readable category in `featureMeta.<feature>.kind` that says *what* a
feature is and how "it works" is checked: `config` (pure configuration —
validated by eval + a validator such as `niri validate`), `cli` (a binary on
PATH, `--version`/smoke → exit 0), `service` (a systemd unit `active` + port
listen), `gui` (the process starts and holds a window in the session). It sets
the rigor level of the **feature test** — concretely, it decides which
**Provides** a feature is obliged to declare, and `feature-coverage` hard-fails
when the obligation is unmet.
_Avoid_: type, category.

**Provides** (`featureMeta.<feature>.provides`):
What a feature puts on the system, declared rather than asserted by hand:
`systemBins`, `userBins`, `units`, `userUnits`, `ports`, `files`, `userFiles`.
`mkFeatureTest` turns each entry into the corresponding assertion, so the
boot/activation/PATH lines every **feature test** used to hand-copy live in one
place. `userUnits` are units of the account's own systemd instance (rootless
docker, syncthing); the test account lingers so that instance is up without a
login. A feature test's `testScript` is what's left over — behaviour a
declaration can't express — and is optional. The pairing with **Kind** is what
stops a feature test from existing while asserting nothing: a `cli`/`gui`
feature must name a binary, a `service` must name a unit (`units` or
`userUnits`), unless it is **runtimeUntestable**.
_Avoid_: outputs, artifacts, expectations.

**Requires**:
A feature's explicit dependency list in `featureMeta.<feature>.requires`. The
loader **hard-fails** when a host enables a feature without the full set of its
`requires` also listed — the dependency graph is always the whole truth (for
human and AI). The **feature test** computes the minimal VM closure from it.
_Avoid_: deps, imports (the latter means something else in Nix).

**On demand** (`onDemand` in features.json, `featureMeta.<feature>.onDemand`):
A **feature** that is enabled, but whose package is not installed: a *stub* with
the same commands, launcher entry and icon downloads it on first start, in
exactly the version `flake.lock` pins. Settings, **Requires** and the **feature
test** stay as they are. A **Host** chooses it per feature, and only for programs
somebody opens — a service has to be there before anyone asks for it. An opened
program stays for a month after its last start.
_Avoid_: lazy, deferred, optional.

**Bundle** (`@<name>` in features.json, `flake.bundles`):
A named group of **features**: `@base` (the starting point of every machine),
`@base-desktop` (a screen on top of it), `@workstation` (what Wiktor's own
machines share), `@catalogue` (every program that can be **On demand**). The list
it stands in decides which part it brings: `system`, an account's list, or
`onDemand`. The loader replaces it by its features before anything else looks.
_Avoid_: profile (that is a host built from bundles only), group, role.

**Main agent** (`meta.programs.agent`, feature `main-agent`):
The one coding agent every machine has, chosen like the default browser. The
command `main-agent` and `Mod+C` open it; it gets the shared instructions
(`AI/AGENTS.md`). Other agents stay ordinary features next to it.
_Avoid_: assistant, default AI.

**Machine facts** (`/etc/agents/machine.md`, feature `machine-facts`):
What every agent is told about the computer it runs on, generated from the
configuration. A **feature** adds a line with `flake.agentFacts.<feature>`, a
real **Host** its role and hardware with `flake.machines.<host>`. Facts about a
project belong in that project's own instructions.
_Avoid_: system prompt, host notes.

**Usage history** (feature `usage-history`):
What programs and services on one **Host** used and when each program was last
used, kept there for a limited time. Names, times and amounts only. `doctor`
says what is wrong now, the usage history what has been going on.
_Avoid_: telemetry, monitoring, tracking, metrics.

**Core** (floor):
The irreducible minimum of the system, present in *every* feature test and every
"ambient" host (boot, nix, network, locale, nix-ld) — what remains after the
desktop layer is lifted out of today's `nixos` bag. A feature does **not** list
`core` in **Requires** (it is always underneath). The minimal feature-test VM =
`core` + feature + the `requires` closure.
_Avoid_: base (the `nixos` bag was the "base", but a fat one fused with niri —
`core` is the deliberately slimmed layer).

**Desktop** (feature):
What every graphical session shares: the login screen, sound, file handling, the
terminal. It draws no windows itself, so a host with `desktop` also needs at
least one **Session**. A feature of **Kind** `gui` explicitly
`requires = ["desktop" ...]`. This way a `cli` feature starts on `core` alone and
its feature test detects a hidden dependency on the desktop.
_Avoid_: gui-base, session.

**Session**:
A feature that draws the desktop, marked `session = true` in its `featureMeta`:
`niri` (with the noctalia bar) or `plasma`. A host may enable several; the user
picks one at the login screen. A feature that works in one session only lists it
in **Requires** (`tailnet-devices` requires `niri`).
_Avoid_: desktop environment, compositor, WM.

**Feature test** (Tier 1):
Builds the **minimal** machine = the feature under test + the closure of its
**Requires**, and asserts the feature "works" at the rigor level of its
**Kind**. It runs at the cheapest *level* that can prove what is declared, and
nobody chooses it by hand: **build** (only binaries and files: the machine is
built and searched, nothing boots), **boot** (units, ports or a `testScript`: a
headless `nixosTest`), and the opt-in **launch** (`launch = { command; window;
}`, for the few apps opened every day: the VM starts the app in a headless
compositor and the app has to open its window and keep it). Most of it is generated from **Provides**; the registered
spec (`flake.featureTests.<name>`) carries only the remainder — an extra
`testScript`, `extraNixosModules`, `extraHmModules`, `launch` — and may legitimately be
empty (`{}`). Mandatory for *every* feature (CI fails without it) — even
a trivial feature with a single `systemPackage` must prove its binary runs. It
fails when a feature has an undeclared dependency → it forces modularity
structurally. **User features** are tested on a neutral test account (`tester`),
not on a real login — hardcoding someone's login in a feature breaks its feature
test.
_Avoid_: smoke test, unit test.

**Sandbox** (Tier 1-live):
A *running*, watchable VM for one **Feature** — the same minimal closure the
**feature test** builds, but booted with a real niri session on the right
monitor and driven by the agent (`niri msg`, `grim`, `wtype`, `ydotool` over
ssh; QMP `send-key`/`screendump` for what happens before login). It starts in a
**red state** (`sandbox-base`: core + desktop + sshd + the `tester` account, the
feature absent), and the feature is installed into the *running* machine with
`nixos-rebuild --target-host` — so "it works" is a state the agent watched
appear. Its purpose is *discovery* of what a headless assertion cannot see (a
window that never maps, a keybind pointing at a stale store path); `nix flake
check` remains the only automated gate. Whatever it discovers is **hardened**
afterwards: expressible headlessly → into the feature test, otherwise → into
**feature notes**. Driven by the `/nix-sandbox` skill, run by `nix run
.#sandbox`.
_Avoid_: dev VM, staging, manual test.

**Check script** (`check.sh`):
A feature's *live-runtime* assertions — plain `sh`, run inside the **Sandbox**
guest, one `ok:`/`fail:` line per claim. Written *before* the implementation and
proven to fail on `sandbox-base` first (`sandbox red <feature>` refuses a check
that passes without the feature). Sits next to the feature's `.nix` and
`notes.md` as `<feature>/check.sh`.
_Avoid_: smoke script, e2e script.

**Host test** (Tier 2, e2e):
A headless test that boots a whole **Host** (or a curated group of features) and
checks assertions *between* features (e.g. "the user is in the docker group AND
`docker run` passes"). This is the "end-to-end" — integration, not isolation.
Rarer, a thinner layer over the feature tests.
_Avoid_: integration test.

**Feature notes** (`notes.md`):
A dated record of a feature's **non-executable** knowledge: upstream quirks, "why
this workaround", environment gotchas. Read before working on a feature (so
known problems aren't re-derived from scratch) and appended with a date when
something new is resolved. The boundary with the **feature test**: a
*reproducible* bug goes into the feature test as an assertion (it won't rot);
feature notes hold only what can't sensibly be encoded in a test. Entry
structure: `Symptom → Cause → Fix`.
_Avoid_: README, docs.

**runtimeUntestable** (flag in `featureMeta`):
Marks a feature whose *runtime* can't be verified
in a VM (no hardware — `nvidia`/`wacom`/`mouse`; no real network/SOPS key —
`eduroam`/`home-wifi`/`sops`). Such a feature **still has a feature test**, but it
only checks that the module integrates and the system boots (eval/boot
regression), not the hardware/secret itself.
_Avoid_: untestable, skip.

**Work user**:
A second ordinary Unix account (`work`) on the same **Host** as the main user —
separation of *data and identity* (profiles, accounts, secrets, history), not of
executability (no MAC). No sudo, homeMode 700. A **managed** account: its **user
features** are switched and activated by the main user — the right to rebuild the
system would equal root and void the isolation.
_Avoid_: separate host, work VM, work account as a machine.

**Switchboard**:
A TUI (feature `switchboard`, binary `switchboard`) for managing the feature
lists of real **hosts** — separately for the `system` section and each
`users.<login>` (including the **work user**, in the main user's hands):
checkboxes with search, explicit **Requires** closure on selection, a feature
diff as confirmation, finishing through `nh os test`/`switch`; globally it also
bumps `flake.lock`. It edits host data files — it never touches `.nix`.
_Avoid_: features-cli, manager, panel.

**ISO** (minimal installer):
A single **generic** installer image (host `iso`), bootable on any machine. It is
not a "laptop image", a "desktop image", or a live desktop — it is an install
environment carrying only what is needed to partition a disk, get networking up
and run `nixos-install`. The target **host** is chosen at install time
(`nixos-install --flake .#desktopNixos | .#laptopNixos`), which fetches that
host's closure; the image's own contents never affected an install. It therefore
omits the graphical session entirely, along with hardware features
(`nvidia/wacom/mouse`) and secret-dependent ones (`sops/git/eduroam/...`), which
can't activate without the machine's key.
_Avoid_: per-machine image, per-host installer, live image.

**Release** (rolling `latest`):
A single, overwritten GitHub release under the tag `latest`, carrying the latest
**ISO** + `checksums.txt` as one file each. A stable download URL instead of
dated history. GitHub rejects assets >= 2 GiB, so the image staying under that
limit is what keeps the release a single download rather than `split` parts.
_Avoid_: snapshot, versioned release.

### Flagged ambiguities

- **"image"** is sometimes confused with "an image of a specific machine". In
  this repo we ship **one generic ISO**; per-machine images were rejected because
  after filtering out hardware and secrets, `iso-desktop` and `iso-laptop` would
  be nearly identical.

### Example dialogue

> — Let's cut a new **release**.
> — OK, a push to `main` builds the **ISO** from the `iso` host and overwrites
>   the `latest` tag.
> — And how do I install a laptop from it?
> — You boot the same **ISO** and run `nixos-install --flake .#laptopNixos` — the
>   **host** choice happens at install time, not at download time.
>
> — I want slack on the work account.
> — `slack` is a **user feature** — with Switchboard you add it to `users.work`
>   on the desktop and activate it as wiktor; the **work user** is a managed
>   account.
> — And how does the work git know which email to commit with?
> — From the **Identity**: `meta.users.work` points at the secret with the work
>   email, and the `git` feature receives it injected — it knows no login itself,
>   which its **feature test** on the `tester` account enforces.
