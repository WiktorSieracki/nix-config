# vpsNixos — notes

A headless cloud VPS: the T3 Code server (`t3code-server`), the coding agents,
and the repos. No desktop. Reached only over the tailnet (t3code via Tailscale
Serve) and SSH on 22.

## Provider choice (2026-11-01)

Sized for Hetzner Cloud **CX33** (4 vCPU / 8 GB / 80 GB, €8.49 + €0.50 IPv4
net, hourly). Upgrade in place to CX43 (8 / 16 / 160) if builds get tight.
OVH VPS-2 in Warsaw (4 / 8 / 75, 30.77 PLN net, 12 months upfront) is the
cheaper alternative closer to home. Both are KVM with the disk at `/dev/sda`,
which is what `disko.nix` assumes; check `lsblk` in the rescue system first —
if the provider exposes `/dev/vda`, change both `disko.nix` and
`boot.loader.grub.devices`.

## The live server (2026-11-01)

Hetzner Cloud project `nix-vps`, server `vps-nixos`: **cx23** (2 vCPU / 4 GB /
40 GB) in **hel1**, IPv4 `89.167.89.171`, IPv6 `2a01:4f9:c015:fc8e::1`. CX33
was not orderable in any location that day (`hcloud server-type describe
cx33`), so the host runs on a cx23 with zram; `hcloud server change-type
vps-nixos cx33` (server powered off) once it's back. Booted BIOS, disk
`/dev/sda`, installed by nixos-anywhere from an ubuntu-24.04 image.

## Install (nixos-anywhere)

1. Order the server with any Linux image and your SSH key; boot it into the
   rescue system (Hetzner: Rescue → linux64), or just use the stock image —
   nixos-anywhere kexecs into a NixOS installer either way.
2. The VPS has its **own** key: sops decrypts with its ssh host key
   (`hosts/vps-nixos/sops.nix`), never wiktor's `~/.ssh/id_ed25519`, and
   only `secrets-vps.yaml` is encrypted to it. Its private half lives
   encrypted in that file as `vpsHostKey`; stage it in a tmpfs dir:

   ```bash
   tmp=$(mktemp -d "$XDG_RUNTIME_DIR/vps.XXXX")
   install -d -m 755 "$tmp/etc/ssh"
   (umask 077; sops -d --extract '["vpsHostKey"]' secrets-vps.yaml > "$tmp/etc/ssh/ssh_host_ed25519_key")
   ssh-keygen -y -f "$tmp/etc/ssh/ssh_host_ed25519_key" > "$tmp/etc/ssh/ssh_host_ed25519_key.pub"
   ```

3. Install (formats the disk from `disko.nix`):

   ```bash
   nix run github:nix-community/nixos-anywhere -- \
     --flake .#vpsNixos --extra-files "$tmp" root@<ip>
   rm -rf "$tmp"
   ```

   Its public host key is known in advance (for `known_hosts`):
   `ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKKVozCO3BZQzHQM+bu0lpJvyaTYWQaccYGCwpc1I44d`.

4. `ssh wiktor@<ip>` → `sudo tailscale up --operator=wiktor` (opens a login
   URL). The `--operator` matters: a bare `tailscale up` resets the operator
   that the `tailscale` feature sets via `tailscaled-set.service`, and
   t3code's `tailscale serve` then fails with `permission-denied` — while the
   unit stays `active`, it just logs "Failed to configure Tailscale Serve"
   (measured 2026-11-01). The other cause of `permission-denied` is a directory
   published with `tailscale serve --set-path … <dir>`: see
   `modules/features/gazeta/notes.md`. Fix a reset operator after the fact:
   `sudo systemctl restart tailscaled-set; systemctl --user restart t3code`.
   Then `tailscale serve status` shows `https://vps-nixos.<tailnet>.ts.net`; `journalctl --user -u t3code`
   prints the pairing URL/token (`t3 pair` mints a new one).
   Pair each client with its own token, `t3 pair --tailscale --ttl 1h --label
   <client>`, and enter it **in the app** (Add environment → address + code,
   or the in-app scanner). The token is single-use: opening the link or
   scanning the QR with the phone camera lets the browser consume it, and the
   app then reports "The environment credential is invalid" (2026-11-01).
   `t3 auth session list` shows who is paired.
   Then turn off **key expiry** for the new machine in the Tailscale admin
   console, or it leaves the tailnet after 180 days
   (`modules/features/tailscale/notes.md`).
5. Give the VPS its own GitHub identity — again never your personal key:
   `ssh-keygen -t ed25519 -C wiktor@vpsNixos` on the box, then add the
   `.pub` to GitHub (`gh ssh-key add`, or a per-repo deploy key for tighter
   scope). Revoke it on GitHub if the VPS is ever compromised.
6. Log Claude Code in once with `claude auth login` (claude.ai account). It
   prints a URL; open it anywhere, then paste the **whole** code (`xxx#yyy`,
   from the same run) back. A code from an earlier run, or one mangled by a
   phone keyboard, fails with "Login failed: 400". Pasting via `tmux
   send-keys -l` works (2026-11-03). Credentials land in
   `~/.claude/.credentials.json` and refresh themselves. A full login, unlike
   a `claude setup-token` token (`CLAUDE_CODE_OAUTH_TOKEN`, used here until
   2026-11-03), also loads the claude.ai connectors (Gmail, Drive, Calendar…)
   into `claude mcp list` and the t3code sessions. Google sign-in from a datacenter IP often hits extra
   verification — route through the desktop as a Tailscale exit node for that.

## Updating

```bash
nh os switch -H vpsNixos --target-host vps-nixos   # tailnet only; port 22 is closed publicly
```

Builds locally, copies the closure, activates remotely.

Without a TTY (an agent's shell), add `-e passwordless`: `nh` otherwise tries to
read a sudo password and fails, though sudo needs none here.

## If it left the tailnet

SSH is open on the tailnet only and the account has no password, so neither
`ssh` to the public address nor the provider's login prompt helps.

1. Look at the admin console first. "Expired" next to the machine: its `…` menu →
   **Temporarily extend key** brings it back for 30 minutes. Choose **Disable key
   expiry** in that time. Do not run `tailscale up --force-reauth` over ssh: it can
   cut the connection it runs on.
2. If that is not enough, boot the provider's rescue system, mount `/dev/sda3` and
   repair it with `nixos-enter`, or install again as above.

## Testing locally

`nix build .#nixosConfigurations.vpsNixos.config.system.build.vmWithDisko`
boots the exact disk layout in QEMU. sops-backed secrets fail there (no key),
everything else comes up (verified 2026-11-01: no failed units, `t3code` answers
on 127.0.0.1:3773 and waits for `tailscale up`). It boots the kernel directly,
so the GRUB BIOS/ESP install is only exercised by the real first boot — if the
VPS doesn't come up, check the provider's console for the GRUB stage first.

## Restarting by itself

**2027-01-01** — `self-restart.nix`: a kernel panic restarts the VPS after 10 s,
and the hardware watchdog restarts it when PID 1 hangs for 20 s. Before, it would
have stayed down until somebody used the provider's panel. Prevention: no hang
was seen on it.

Only here, and a check guards that. At the desktop or the laptop a restart can
throw away unsaved work, and `panic_on_oops` turns a small driver error into a
lost session. t3os, where the idea is from, also met PCs with a broken watchdog
that restarted in a loop.

Not confirmed: what the provider's hypervisor does when the watchdog fires. QEMU
resets the machine by default, and the test relies on that. If the VPS ever
turns off instead, remove the two `…WatchdogSec` lines and keep the panic ones.
Out of a restart loop: provider's console, older version in the GRUB menu.

## Access to the other hosts

**2026-12-28** — The VPS key opens no account on the desktop or the laptop
(`isolation.nix`, `checks.vps-isolation`). It could log in to the laptop as
`wiktor` from 2026-12-21, which gave it sudo and the personal key there (#98).
Switch the laptop on the laptop itself or from the desktop. A command limited to
"deploy `main`" would not be safer: the VPS merges to `main` (`weekly-update`),
so it would still decide what runs there as root.

This covers ssh. A T3 Code environment link is a separate grant: it lets agents
on one machine work on the other as its user, and it lives in T3 Code, not here.
Review it under Settings → Sharing & access on the machine that is reached.

## Repos on the box

`~/Projects/praca-magisterska` is a plain clone: move work with git. Its PDF is
built elsewhere, as texliveFull (5.8 GiB) is deliberately not on this disk.
`~/Projects/second-brain` comes from the desktop through `syncthing`, without its
`.git`.

## Secrets

`secrets-vps.yaml` (recipients: wiktor + the VPS host key, `.sops.yaml`)
holds `studentEmail`, `personalEmail` (git identity, `flake.meta.users.wiktor.emailSecret`), `cachixAuthToken`,
`firecrawlApiKey`, `openrouterApiKey` (exported as `FIRECRAWL_API_KEY` /
`OPENROUTER_API_KEY` by the `firecrawl-api` / `openrouter-api` features) and
`vpsHostKey`. `claudeCodeOauthToken` is a leftover nothing reads anymore —
drop it with `sops unset secrets-vps.yaml '["claudeCodeOauthToken"]'` on the
desktop (the VPS can't decrypt the file itself). A feature added here that declares a new `sops.secrets.<x>`
needs `<x>` copied into this file (`sops secrets-vps.yaml`), or activation
fails on the missing key.

The Firecrawl and OpenRouter keys started as copies of the laptop's. To give
the VPS its own (so a leak there can be revoked without touching the other
machines), create new keys at firecrawl.dev/app/api-keys and
openrouter.ai/settings/keys, replace them with `sops secrets-vps.yaml`, and
switch. Rotating the host key: generate a new one, swap the
`&vpsNixos` age key (`ssh-to-age`), `sops updatekeys secrets-vps.yaml`, replace
`vpsHostKey`, put the key on the box and switch.
