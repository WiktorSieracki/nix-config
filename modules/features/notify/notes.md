# feature notes: notify

*Last updated: 2027-01-02*

Any service that fails, system or user, sends its name, the host and the result
to the phone. `notify-phone TITLE [TEXT]` sends anything else:
`nh os switch && notify-phone "switch done"`. Log lines are never sent.

## Turning it on

Only `desktopNixos` enables this (2027-01-02), over the public ntfy.sh. The code
speaks the ntfy protocol and knows only one URL, so public or self-hosted ntfy is
a matter of what the secret says. ntfy.sh can read the messages: the host, the
unit's name and its result.

1. Make a topic nobody can guess and put its URL into the file the host reads, as
   `notifyUrl`: `secrets.yaml` for the desktop and the laptop (already there),
   `secrets-vps.yaml` for the VPS. This neither prints it nor leaves it in the
   shell's history. A host without the key fails to activate.

   ```
   openssl rand -hex 16 | sed 's|.*|"https://ntfy.sh/&"|' | sops set --value-stdin secrets.yaml '["notifyUrl"]'
   ```
2. Show the topic on your own screen, as text and as a QR code, and subscribe to it
   in the ntfy app. The code holds an `ntfy://` link, which Android hands to the
   app; if the camera does not offer that, type the part after the last `/` under
   "Subscribe to topic".

   ```
   sops decrypt --extract '["notifyUrl"]' secrets.yaml | sed 's|^https|ntfy|;s|$|\n|' | tee /dev/stderr | tr -d '\n' | nix run nixpkgs#qrencode -- -t ANSIUTF8
   ```
3. Add `"notify"` to `system` in the host's `features.json`, switch, and reboot.
   User services read the secret through the `notify` group, which a running user
   manager does not pick up. Logging out is not enough for an account that lingers,
   and wiktor's does.
4. `systemd-run --unit=notify-test false`, then the same with `--user`: two
   messages.

A host that enables the feature also puts its test back into CI.

## What sends nothing

- A stop, also when the program answers it with exit status 130 or 143. T3 Code
  exits with 130 at every stop, 10 times in the week before this was written.
- A repeated failure: one message until the unit has been quiet for an hour, and
  a reminder a day for one that never stops failing. A reboot starts afresh.
- A unit that never ran because of a dependency. The dependency reports itself.
- Programs started from the launcher or autostart (`app-*.service`); those are
  `crash-report`'s. Scopes are not services either.
- A service with `RestartMode=direct`: systemd skips `OnFailure=` for it. Use that
  for a unit that is expected to fail until something else is ready.
- A service that logs an error and keeps running.
- A failure during a shutdown, or one whose message found no network for about a
  minute.

## Gotcha: the sender must not depend on sysinit.target (2026-12-28)

A service has `Requires=sysinit.target` by default. When a unit inside that target
fails at boot, starting the sender asks for the target again, which starts the
failed unit again, and so on: the test VM never finished booting. Hence
`DefaultDependencies=no` on `notify-failure@`.
