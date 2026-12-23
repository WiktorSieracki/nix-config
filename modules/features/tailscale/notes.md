# feature notes: tailscale

The Tailscale VPN feature — the `tailscaled` systemd service with `useRoutingFeatures = "client"`.

## Gotchas

**2026-06-26** — `tailscaled.service` starts in the VM test, but needs access to the Tailscale control-plane (`login.tailscale.com`) to join the network.
Symptom: `tailscale up` in the VM hangs without an auth key.
Cause: The feature test only checks that the unit is active (not that the network is established) — a deliberate Tier 1 limitation.
Fix: An e2e test (Tier 2) should verify actual connectivity using `TS_AUTHKEY`.

**2026-12-23** — After a resume the desktop showed as offline to the whole tailnet for ~15 min, while it answered pings and ssh.
Symptom: `Self.Online` is false, and `map response long-poll timed out!` repeats every 2 min in the `tailscaled` log (also seen on 12-19 and 12-22).
Cause: WiFi got IPv6 before ethernet did, so tailscaled reached the control plane from the WiFi address; the default route then moved to ethernet and that connection went dead. tailscaled retries over the same connection until the kernel drops it (`ss -tnpoi` shows unsent data and a growing `backoff`).
Fix: `net.ipv4.tcp_retries2 = 8` (it covers IPv6 too) drops it after ~100 s. Lowering it on the live, stuck desktop brought it back online at the connection's next retransmit.
