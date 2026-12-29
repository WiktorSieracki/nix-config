# feature notes: modrinth

## 2026-12-29 — turbo patched for rustc 1.100

nixpkgs' `turbo` 2.11.14, which builds the app's frontend, does not compile with
rustc 1.100: `box` patterns were removed (E0557). The feature rewrites them to
`deref!()`, as upstream does in vercel/turborepo#14365. nixpkgs' own fix is
NixOS/nixpkgs#607394 (turbo 2.11.17). Once it is in, `--replace-fail` breaks the
build: remove `turbo-unwrapped` and `modrinth-app-unwrapped` from `modrinth.nix`.
`sunshine` requires `modrinth`, so its test fails together with this one.
