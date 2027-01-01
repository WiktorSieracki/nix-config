# machine-facts — feature notes

2027-01-01: Created (issue #194). The idea comes from t3os:
<https://github.com/pingdotgg/t3os/blob/719de94f7dba52f1220266313732c5facbaf1d67/stick/root/etc/t3os/AGENTS.md>

Where each agent reads `/etc/agents/machine.md`:

- Claude Code: `/etc/claude-code/CLAUDE.md`, its documented managed-policy
  memory (<https://code.claude.com/docs/en/memory>). It is loaded next to
  `~/.claude/CLAUDE.md`, so the shared `AGENTS.md` stays a link that is edited
  in place.
- Codex: `developer_instructions` in `/etc/codex/config.toml`, the system config
  layer. It is the lowest layer: a `developer_instructions` in
  `~/.codex/config.toml`, a project or `-c` **replaces** the facts. Do not move
  it to `/etc/codex/managed_config.toml`: legacy, and it overrides the user and
  `-c`.
- opencode and antigravity do not get it yet.

The laptop's RAM is not recorded: run `free -h` there and fill in `memoryGiB` in
`modules/hosts/laptop-nixos/default.nix`.

Adding a fact: `flake.agentFacts.<feature>` (or `<feature>/<what>`) is a function
`{lib, nixos}` → list of one-line strings; it is dropped with its feature. A
fact about one machine goes to `flake.machines.<host>.facts`. Keep it short:
every session pays for it, and the limit is 40 lines. The repo is public.
