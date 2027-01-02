# feature notes: cli-tools

**2027-01-01** — Why this set. Agents kept running into missing tools: `jq:
command not found` ended commands in 11 of 191 Claude Code sessions on the
desktop, `file` in 4. Claude Code brings its own `rg` as a shell function;
scripts, Codex and plain `ssh host 'rg …'` do not have it.

What does not belong here: compilers, language toolchains, FFmpeg, ImageMagick.
A project that needs them brings them in its own flake (`nix flake init -t
<this repo>#java`), and `,` runs a rare tool once. The set is in `@base`, which
has a size budget.

Idea: the package list of t3os (github.com/pingdotgg/t3os).
