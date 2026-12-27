# feature notes: bitwarden

*Last updated: 2026-12-27*

- The browser extension is installed separately by the `firefox` and `brave`
  features; this feature adds the desktop app and the `bw` CLI.

## 2026-12-27 — unlocking with the fingerprint or the system password

Bitwarden asks polkit (`com.bitwarden.Bitwarden.unlock`), and polkit needs an
agent in the session to show the question. Under niri that is noctalia's
`polkit-agent` plugin (`noctalia-plugins`), Plasma has its own. With the
`fingerprint` feature the question takes a finger first, then the password.

Switched on by hand, per account, because it lives in the app's own settings:

1. Desktop app: Settings -> Security -> "Unlock with system authentication".
2. Browser: extension -> Settings -> Account security -> "Synchronize unlock with
   desktop", with the desktop app running.

The system password opens the vault as well once this is on.

The app starts with the session, in the tray (`--autostart`). That needs the
app's own "keep running in the background", which is on by default. The first
unlock after a start takes the master password: Bitwarden can keep the vault key
in the login keyring instead (untick "Require master password on app restart"),
but then any program of the account can read it.
