# feature notes: gazeta

*Last updated: 2026-12-28*

The repo that makes the newsletter is `~/Projects/gazeta` on the VPS (a plain
clone, not managed here). `just publish` there writes `public/`, which this
feature puts at `https://vps-nixos.<tailnet>.ts.net/gazeta/`.

## Why not `tailscale serve <directory>` (#78)

That is how it was published by hand on 2026-11-29. tailscaled lets only root
change a serve config that holds a filesystem path (`must be root to serve a path
or Unix socket`), and it checks the whole config, not the part that changes. So
the operator lost the right to publish anything, and T3 Code logged
`permission-denied` at its next restart. The operator counts as root only if
tailscaled can see that they may `sudo tailscale`. Reproduced on a headscale
tailnet in the feature test.

## First switch on the VPS

Nothing to do by hand: `gazeta-publish` runs as root and writes to the same mount
point, which replaces the old path. Check with `tailscale serve status`: both
lines should say `proxy`.

## Gotchas

- Keep the slash at the end of `/gazeta/`. The pages link relatively, and a proxy,
  unlike a directory, does not redirect to the address with the slash.
- `gazeta-publish` is `Type=exec`, not `oneshot`. A oneshot that retries keeps
  `multi-user.target` waiting for as long as the tailnet is down.
- Stopping the unit leaves the page published, as `tailscale serve --bg` does.
  Take it down with `sudo tailscale serve --https=443 --set-path=/gazeta/ off`.
