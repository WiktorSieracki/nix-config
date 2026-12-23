// Unit tests for devices.js — the pure logic behind the noctalia plugin.
// Run with `node --test` (the plugin derivation does this in its checkPhase).
//
// devices.js is a QML JavaScript resource (`.pragma library`, no exports), so
// it is evaluated in a vm context instead of imported as a module.
import assert from "node:assert/strict";
import {spawnSync} from "node:child_process";
import {chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {test} from "node:test";
import vm from "node:vm";

const src = readFileSync(new URL("./devices.js", import.meta.url), "utf8")
  .replace(/^\.pragma library.*$/m, "");
const D = vm.createContext({});
vm.runInContext(src, D);

const NOW = Date.parse("2026-12-23T12:00:00Z");
const NEVER = "0001-01-01T00:00:00Z";
const node = (name, over = {}) => ({
  HostName: name,
  DNSName: `${name.toLowerCase()}.tail1234.ts.net.`,
  OS: "linux",
  Online: true,
  Active: false,
  CurAddr: "",
  Relay: "waw",
  LastSeen: NEVER,
  TailscaleIPs: ["100.64.0.1", "fd7a::1"],
  ...over,
});
const status = (self, peers, over = {}) => JSON.stringify({
  BackendState: "Running",
  Self: self,
  Peer: Object.fromEntries(peers.map((p, i) => [`key${i}`, p])),
  ...over,
});
const parse = (self, peers, over) => JSON.parse(JSON.stringify(D.parseStatus(status(self, peers, over), NOW)));
const one = (over) => parse(node("me"), [node("peer", over)]).devices.find((d) => !d.self);

test("this device comes first, then online by name, then offline by name", () => {
  const {state, devices} = parse(node("laptopNixos"), [
    node("zeta"), node("beta", {Online: false}), node("Alpha"), node("aaa", {Online: false}),
  ]);
  assert.equal(state, "Running");
  assert.deepEqual(devices.map((d) => d.name), ["laptopNixos", "Alpha", "zeta", "aaa", "beta"]);
  assert.deepEqual(devices.map((d) => d.online), [true, true, true, false, false]);
  assert.equal(devices[0].detail, "This device");
});

test("a tailnet with no peers has a null Peer map", () => {
  assert.equal(parse(node("me"), [], {Peer: null}).devices.length, 1);
});

test("a stopped or logged-out backend reports its state and no devices", () => {
  // Stopped backends still list peers, with stale Online flags.
  for (const BackendState of ["Stopped", "NeedsLogin"])
    assert.deepEqual(parse(node("me"), [node("x")], {BackendState}), {state: BackendState, devices: []});
});

test("garbage throws so the caller can surface it", () => {
  assert.throws(() => D.parseStatus("", NOW));
});

test("the path is claimed only for a peer with an active connection", () => {
  assert.equal(one({Active: true, CurAddr: "1.2.3.4:41641"}).detail, "Direct connection");
  assert.equal(one({Active: true}).detail, "Via relay (WAW)");
  // Relay is only the home region of an idle peer, not the path in use.
  assert.equal(one({}).detail, "Online");
});

test("offline devices say when they were last seen", () => {
  const seen = (LastSeen) => one({Online: false, LastSeen}).detail;
  assert.equal(seen("2026-12-23T11:59:40Z"), "Last seen just now");
  assert.equal(seen("2026-12-23T11:46:00Z"), "Last seen 14 min ago");
  assert.equal(seen("2026-12-23T09:30:00Z"), "Last seen 2 h ago");
  assert.equal(seen("2026-12-22T11:00:00Z"), "Last seen 1 day ago");
  assert.equal(seen("2026-12-13T12:00:00Z"), "Last seen 10 days ago");
  assert.equal(seen(NEVER), "Offline");
  assert.equal(seen(undefined), "Offline");
});

test("Mullvad exit nodes are not devices", () => {
  const {devices} = parse(node("me"), [node("se-got", {DNSName: "se-got.mullvad.ts.net."})]);
  assert.equal(devices.length, 1);
});

test("a localhost HostName falls back to the tailnet name", () => {
  const d = one({HostName: "localhost", DNSName: "galaxy-s24-fe.tail1234.ts.net.", OS: "android"});
  assert.equal(d.name, "galaxy-s24-fe");
  assert.equal(d.icon, "device-mobile");
});

test("icons follow the OS, then the name", () => {
  assert.equal(one({OS: "iOS"}).icon, "device-mobile");
  assert.equal(one({HostName: "laptopNixos"}).icon, "device-laptop");
  assert.equal(one({HostName: "vps-nixos"}).icon, "server");
  assert.equal(one({HostName: "desktopNixos"}).icon, "device-desktop");
});

test("ip is the IPv4 one", () => {
  assert.equal(one({TailscaleIPs: ["fd7a::2", "100.64.0.9"]}).ip, "100.64.0.9");
});

test("actions: ssh to online Linux peers, wake only the offline desktop", () => {
  assert.equal(one({}).canSsh, true);
  assert.equal(one({Online: false}).canSsh, false);
  assert.equal(one({OS: "android"}).canSsh, false);
  assert.equal(parse(node("me"), []).devices[0].canSsh, false);
  assert.equal(one({HostName: "desktopNixos", DNSName: "desktopnixos.t.ts.net.", Online: false}).canWake, true);
  assert.equal(one({HostName: "desktopNixos", DNSName: "desktopnixos.t.ts.net."}).canWake, false);
  assert.equal(one({Online: false}).canWake, false);
});

test("only the desktop can be shut down, and never from itself", () => {
  const desktop = {HostName: "desktopNixos", DNSName: "desktopnixos.t.ts.net."};
  assert.equal(one(desktop).canPowerOff, true);
  assert.equal(one({...desktop, Online: false}).canPowerOff, false);
  assert.equal(one({}).canPowerOff, false);
  assert.equal(parse(node("desktopNixos"), []).devices[0].canPowerOff, false);
});

test("battery: level, status and current read from the phone", () => {
  const battery = (text) => JSON.parse(JSON.stringify(D.parseBattery(text)));
  assert.deepEqual(battery("84\nNot charging\n0\n"), {level: 84, charging: false, low: false});
  assert.deepEqual(battery("40\nCharging\n350\n"), {level: 40, charging: true, low: false});
  // The A71 has reported "Charging" for hours while draining.
  assert.deepEqual(battery("15\nCharging\n-10\n"), {level: 15, charging: false, low: true});
  assert.deepEqual(battery("20\nDischarging\n-300\n"), {level: 20, charging: false, low: true});
});

test("an unreadable battery is null, not 0%", () => {
  for (const text of ["", "cat: Permission denied", "\nCharging\n1"])
    assert.equal(D.parseBattery(text), null);
});

test("battery icon follows charge and level", () => {
  const icon = (level, charging = false) => D.batteryIcon({level, charging});
  assert.equal(icon(50, true), "battery-charging");
  assert.equal(icon(100), "battery-4");
  assert.equal(icon(84), "battery-3");
  assert.equal(icon(5), "battery");
});

const DESKTOP = {HostName: "desktopNixos", DNSName: "desktopnixos.t.ts.net."};
const withSleep = (state, over = {}) => JSON.parse(JSON.stringify(D.withSleep(
  parse(node("me"), [node("Alpha", {Online: false}), node("zeta"), node("desktopNixos", {...DESKTOP, ...over})]).devices, state)));
const desktopOf = (devices) => devices.find((d) => d.host === "desktopnixos");

test("only the desktop can be put to sleep, and never from itself", () => {
  assert.equal(one(DESKTOP).canSleep, true);
  assert.equal(one({...DESKTOP, Online: false}).canSleep, false);
  assert.equal(one({}).canSleep, false);
  assert.equal(parse(node("desktopNixos"), []).devices[0].canSleep, false);
});

test("a sleeping desktop is asleep whatever tailscale still says about it", () => {
  for (const Online of [true, false]) {
    const devices = withSleep("asleep", {Online});
    const d = desktopOf(devices);
    assert.deepEqual(
      [d.asleep, d.online, d.detail, d.canWake, d.canSleep, d.canPowerOff, d.canSsh],
      [true, false, "Asleep", true, false, false, false]);
    // Between the online and the offline devices.
    assert.deepEqual(devices.map((x) => x.name), ["me", "zeta", "desktopNixos", "Alpha"]);
  }
});

test("a desktop falling asleep says so and takes no other power action", () => {
  const d = desktopOf(withSleep("requested"));
  assert.deepEqual([d.asleep, d.online, d.detail, d.canSleep, d.canPowerOff], [false, true, "Falling asleep…", false, false]);
});

test("without a sleep request nothing changes", () => {
  assert.equal(desktopOf(withSleep("")).asleep, false);
  assert.equal(desktopOf(withSleep("", {Online: false})).asleep, false);
});

test("a desktop that answers is online even if the control plane lost it", () => {
  const peers = [node("Alpha", {Online: false}), node("zeta"), node("desktopNixos", {...DESKTOP, Online: false})];
  const raw = D.parseStatus(status(node("me"), peers), NOW).devices;
  assert.equal(D.desktopOffline(raw), true);

  const devices = D.withReach(raw, true);
  const d = desktopOf(devices);
  assert.deepEqual(
    [d.online, d.detail, d.canWake, d.canSsh, d.canPowerOff, d.canSleep],
    [true, "Online", false, true, true, true]);
  // It moves up among the online devices; other offline ones stay offline.
  assert.equal(devices.map((x) => x.name).join(), "me,desktopNixos,zeta,Alpha");
  assert.equal(devices.at(-1).online, false);

  assert.equal(desktopOf(D.withReach(raw, false)).canWake, true);
  // Put to sleep from the panel still wins over an old answer.
  assert.equal(desktopOf(D.withSleep(devices, "asleep")).online, false);
});

test("there is nothing to ask when the desktop is online, absent or this device", () => {
  const offline = (self, peers) => D.desktopOffline(D.parseStatus(status(self, peers), NOW).devices);
  assert.equal(offline(node("me"), [node("desktopNixos", DESKTOP)]), false);
  assert.equal(offline(node("me"), [node("zeta", {Online: false})]), false);
  assert.equal(offline(node("desktopNixos", {Online: false}), []), false);
});

test("sleep state follows whether the desktop answers", () => {
  assert.equal(D.nextSleepState("requested", true), "requested");
  assert.equal(D.nextSleepState("requested", false), "asleep");
  assert.equal(D.nextSleepState("asleep", false), "asleep");
  assert.equal(D.nextSleepState("asleep", true), "");
  assert.equal(D.nextSleepState("", false), "");
});

// Runs the remote command against stubs: nothing here can suspend a machine.
function runSleepCommand(blockInhibited, inhibitors = "[]") {
  const dir = mkdtempSync(join(tmpdir(), "sleep-"));
  try {
    const stub = (name, body) => {
      writeFileSync(join(dir, name), `#!/bin/sh\n${body}\n`);
      chmodSync(join(dir, name), 0o755);
    };
    stub("busctl", `echo 's "${blockInhibited}"'`);
    stub("systemd-inhibit", `echo '${inhibitors}'`);
    stub("sudo", `echo "sudo $*"`);
    for (const name of ["systemctl", "systemd-run"])
      stub(name, "echo unexpected; exit 99");
    const r = spawnSync("sh", ["-c", D.SLEEP_COMMAND], {env: {PATH: `${dir}:${process.env.PATH}`}, encoding: "utf8"});
    return {status: r.status, out: r.stdout.trim()};
  } finally {
    rmSync(dir, {recursive: true});
  }
}

test("the remote command suspends only when nothing blocks sleep", () => {
  const free = runSleepCommand("handle-power-key:handle-suspend-key");
  assert.equal(free.status, 0);
  assert.match(free.out, /^sudo -n systemd-run .*systemctl suspend$/);

  const list = JSON.stringify([
    {who: "UPower", what: "sleep", why: "Pause device polling", mode: "delay"},
    {who: "niri", what: "handle-power-key", why: "Power key handling", mode: "block"},
    {who: "T3 Code", what: "idle:sleep", why: "Agents are working", mode: "block"},
  ]);
  const blocked = runSleepCommand("sleep:handle-power-key", list);
  assert.equal(blocked.status, D.SLEEP_BLOCKED);
  assert.equal(D.sleepBlockers(blocked.out), "T3 Code: Agents are working");
});

test("an unreadable blocker list still gives a message", () => {
  assert.equal(D.sleepBlockers("garbage"), "Something on it is blocking sleep");
  assert.equal(D.sleepBlockers("[]"), "Something on it is blocking sleep");
});
