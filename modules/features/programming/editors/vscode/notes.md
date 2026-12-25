# feature notes: vscode

The VS Code editor feature with an HM profile, extensions (nix4vscode) and nixd LSP config.

## Gotchas

**2026-06-26** — Extensions from `nix4vscode.forVscode [...]` are fixed-output derivations fetched from the VS Code Marketplace.
Symptom: the feature test may fail to build without internet access, or when the extensions aren't in Cachix.
Cause: `programs.vscode.profiles.default.extensions` materializes while building the nixos test.
Fix: The feature test uses `extraHmModules` with `lib.mkForce []` to zero out the extension list — we only check that the `code` binary is on PATH.

**2026-08-17** — The `NoctaliaTheme` colour theme never applies on a fresh home (VM / reinstall): VS Code loads the extension's shipped placeholder navy `#070722` instead of the active scheme.
Cause: noctalia doesn't ship a static theme — its `code` template *rewrites* `themes/NoctaliaTheme-color-theme.json` inside the installed extension. It finds that extension by scanning `~/.vscode/extensions` for dirs whose name starts with `noctalia.noctaliatheme-` (trailing dash, `Scripts/python/src/theming/vscode-helper.py`). HM installs the extension as `noctalia.noctaliatheme` (no version) and as a *symlink into the store*, so noctalia neither matches the name nor could write to it. On the author's desktop it only worked because of a hand-installed marketplace copy at `noctalia.noctaliatheme-0.0.5/` — undeclared state the config never reproduced (and a duplicate extension identifier alongside the HM one).
Fix: the extension is excluded from the HM extension list and installed by `home.activation.noctaliaVscodeTheme` as a writable `noctalia.noctaliatheme-<version>/` copy. The colour JSON is preserved across activations — never clobber what noctalia rendered.

**2026-12-25** — Looking up the extensions was a quarter of the time `nh os switch` spends before it builds anything.
Cause: every call of nix4vscode's `forVscode` parses its whole index again (128 JSON files, 132 MB), and there was one call for the extensions and one for the theme, for each account. Its overlay also brings its own instance of nixpkgs.
Fix: one lookup for all accounts and hosts (`legacyPackages.<system>.vscodeExtensions`), through upstream's `nix/forVscodeVersionRaw.nix` with our `pkgs`, reading only the index files that hold our extensions. The file number is `blake2b256(name)` mod 128 (upstream `crates/exporter/src/exporter.rs`), so an index update does not move an extension; Nix has no blake2b, hence the numbers in `vscode.nix`.
If "Extension … not found in …-vscode-index-shards-from-vscode.nix" appears after a nix4vscode update, upstream changed the number of files or removed the extension: `nix eval --raw .#vscodeExtensionShard --apply 'f: f "publisher.name"'` prints the current one.
