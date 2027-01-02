# feature notes: modrinth

## 2026-12-29 — turbo patched for rustc 1.100 (superseded below)

nixpkgs' `turbo` 2.11.14, which builds the app's frontend, does not compile with
rustc 1.100: `box` patterns were removed (E0557). The feature rewrites them to
`deref!()`, as upstream does in vercel/turborepo#14365. nixpkgs' own fix is
NixOS/nixpkgs#607394 (turbo 2.11.17). Once it is in, `--replace-fail` breaks the
build: remove `turbo-unwrapped` and `modrinth-app-unwrapped` from `modrinth.nix`.
`sunshine` requires `modrinth`, so its test fails together with this one.

## 2027-01-01 — turbo is upstream's binary

Once the desktop installed Modrinth for good (#190), `system-desktopNixos`
compiled the patched turbo (22 to 39 minutes) and then the app (20 to 24), one
after the other, and hit CI's 60-minute limit. turbo is a build tool and does
not end up in the app, so the feature takes the static binary from npm
(`@turbo/linux-64`, MIT) instead. Once nixpkgs' turbo is in cache.nixos.org
again (NixOS/nixpkgs#607394), drop the `turbo` override from `modrinth.nix`.

The app itself still compiles on every build of the desktop: its license list
has `unfreeRedistributable`, so Hydra does not build it and our public cache may
not hold it (`modules/cache-packages.nix`).

Its check phase is off: on the CI runner it compiled the app a second time
(10.5 minutes) for one upstream unit test. The feature test checks the built
package either way.
