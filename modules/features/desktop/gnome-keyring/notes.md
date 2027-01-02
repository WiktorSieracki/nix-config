# notes: gnome-keyring

*Last updated: 2027-01-01*

## The daemon aborts on OpenSession (2027-01-01)

**Symptom**: `gnome-keyring-daemon` dies with SIGABRT, five times on the desktop
since 2026-11-28. The journal says `gkd_secret_service_get_pkcs11_session:
assertion 'client' failed`, then `g_variant_new: expected GVariant of type 'v'`.
**Cause**: a client that connects and calls `OpenSession` at once can be served
before the daemon has registered it. The daemon then builds its reply from NULL,
and GLib aborts. Upstream:
[#190](https://gitlab.gnome.org/GNOME/gnome-keyring/-/work_items/190). 50.0 and
51.1 both have it.
**Likely trigger here**: the Todoist bar plugin starts two `td` at the same
moment every 60 s. The crash of 2027-01-01 fell on that beat; the process itself
was not identified.
**Fix**: `opensession.patch` is
[!112](https://gitlab.gnome.org/GNOME/gnome-keyring/-/merge_requests/112) as of
2027-01-01 (head `8fcdeffe`), not merged then. It is vendored, because the
content behind a merge request URL changes.
**When to drop it**: when this passes, nixpkgs has the fix:
`nix build .#legacyPackages.x86_64-linux.gnome-keyring-opensession-unpatched`.

An overlay, and not a package option: the NixOS module has none, and PAM, D-Bus
and the portal each take `pkgs.gnome-keyring` on their own.
