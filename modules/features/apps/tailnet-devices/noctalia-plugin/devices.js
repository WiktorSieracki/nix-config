.pragma library

// Pure logic of the devices plugin: `tailscale status --json` in, a sorted
// list ready to draw out. Unit-tested in devices.test.mjs.

// The only machine `wake-desktop` can power on (its tailnet name), and so the
// only one that may be shut down or put to sleep from here: it can be brought
// back.
var DESKTOP = "desktopnixos";

// Run on the desktop over ssh (through sh: the login shell is fish). Exits with
// SLEEP_BLOCKED and the list of inhibitors when something, like T3 Code with
// agents at work, blocks sleep; the scheduled suspend could only fail unseen.
// Scheduled a moment ahead, so ssh returns before the network goes.
var SLEEP_BLOCKED = 75;
var SLEEP_COMMAND = "sh -c '"
  + "if busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager BlockInhibited"
  + " | grep -qE \"[\\\":]sleep[\\\":]\"; then"
  + " systemd-inhibit --list --json=short; exit " + SLEEP_BLOCKED + "; fi;"
  + " sudo -n systemd-run --on-active=1 --timer-property=AccuracySec=100ms systemctl suspend'";

function tailnetName(node) {
  return (node.DNSName || "").split(".")[0];
}

function iconFor(os, name) {
  if (/^(android|ios)$/i.test(os))
    return "device-mobile";
  if (/laptop|book/i.test(name))
    return "device-laptop";
  if (/vps|server/i.test(name))
    return "server";
  return "device-desktop";
}

function lastSeen(iso, now) {
  var t = Date.parse(iso || "");
  // Go's zero time (year 1) means "unknown".
  if (!(t > 0))
    return "Offline";
  var min = Math.floor((now - t) / 60000);
  if (min < 1)
    return "Last seen just now";
  if (min < 60)
    return "Last seen " + min + " min ago";
  var h = Math.floor(min / 60);
  if (h < 24)
    return "Last seen " + h + " h ago";
  var d = Math.floor(h / 24);
  return "Last seen " + d + (d === 1 ? " day ago" : " days ago");
}

function detailFor(node, self, now) {
  if (self)
    return "This device";
  if (!node.Online)
    return lastSeen(node.LastSeen, now);
  // For an idle peer Relay is just its home region, not a path in use.
  if (node.Active && node.CurAddr)
    return "Direct connection";
  if (node.Active && node.Relay)
    return "Via relay (" + node.Relay.toUpperCase() + ")";
  return "Online";
}

function toDevice(node, self, now) {
  var host = tailnetName(node);
  // Some Android devices report "localhost" as their HostName.
  var name = node.HostName && node.HostName !== "localhost" ? node.HostName : host;
  var os = node.OS || "";
  // The daemon answered, so this machine is up even if the control plane
  // connection (which Self.Online reflects) is down.
  var online = self || !!node.Online;
  return {
    name: name,
    host: host,
    ip: (node.TailscaleIPs || []).filter(ip => ip.indexOf(":") < 0)[0] || "",
    icon: iconFor(os, name),
    self: self,
    online: online,
    asleep: false,
    detail: detailFor(node, self, now),
    canSsh: !self && online && os === "linux",
    canWake: !online && host === DESKTOP,
    canPowerOff: !self && online && host === DESKTOP,
    canSleep: !self && online && host === DESKTOP
  };
}

function byPresence(a, b) {
  var rank = d => d.self ? 0 : d.online ? 1 : d.asleep ? 2 : 3;
  return (rank(a) - rank(b)) || a.name.toLowerCase().localeCompare(b.name.toLowerCase());
}

// Whether the control plane calls the desktop offline, which is worth checking
// with the desktop itself.
function desktopOffline(devices) {
  return devices.some(d => !d.self && d.host === DESKTOP && !d.online);
}

// Online is the control plane's view. After a resume the desktop can lose that
// connection for minutes while it answers everyone on the tailnet, so its own
// answer wins.
function withReach(devices, answers) {
  if (!answers || !desktopOffline(devices))
    return devices;
  return devices.map(d => d.self || d.host !== DESKTOP ? d : Object.assign({}, d, {
    online: true,
    detail: "Online",
    canSsh: true,
    canWake: false,
    canPowerOff: true,
    canSleep: true
  })).sort(byPresence);
}

// Tailscale can't tell a sleeping machine from a powered-off one, and for a
// while still calls it online. So the plugin remembers that it put the desktop
// to sleep: "" -> "requested" -> "asleep" -> "".
function nextSleepState(state, answers) {
  if (state === "requested" && !answers)
    return "asleep";
  if (state === "asleep" && answers)
    return "";
  return state;
}

function withSleep(devices, state) {
  if (!state)
    return devices;
  var asleep = state === "asleep";
  return devices.map(d => d.self || d.host !== DESKTOP ? d : Object.assign({}, d, {
    asleep: asleep,
    online: !asleep && d.online,
    detail: asleep ? "Asleep" : "Falling asleep…",
    canSsh: false,
    canWake: asleep,
    canPowerOff: false,
    canSleep: false
  })).sort(byPresence);
}

// `systemd-inhibit --list --json=short` in, who blocks sleep and why out.
function sleepBlockers(text) {
  var blockers = [];
  try {
    blockers = JSON.parse(text)
      .filter(i => i.mode.indexOf("block") === 0 && i.what.split(":").indexOf("sleep") >= 0)
      .map(i => i.who + ": " + i.why);
  } catch (e) {}
  return blockers.join("\n") || "Something on it is blocking sleep";
}

// Three lines: capacity, status, current_now (all from the phone's sysfs).
function parseBattery(text) {
  var lines = text.trim().split("\n");
  if (lines.length < 3 || !/^\d+$/.test(lines[0]))
    return null;
  var level = Number(lines[0]);
  // The status alone lies: the A71 has said "Charging" while it was draining.
  var charging = lines[1] === "Charging" && Number(lines[2]) > 0;
  return {level: level, charging: charging, low: level <= 20 && !charging};
}

function batteryIcon(battery) {
  if (battery.charging)
    return "battery-charging";
  var bars = Math.floor(battery.level / 25);
  return bars === 0 ? "battery" : "battery-" + bars;
}

function parseStatus(text, now) {
  var data = JSON.parse(text);
  if (data.BackendState !== "Running")
    return {state: data.BackendState || "Unknown", devices: []};
  var peers = Object.values(data.Peer || {})
    .filter(p => !/\.mullvad\.ts\.net\.?$/.test(p.DNSName || ""))
    .map(p => toDevice(p, false, now))
    .sort(byPresence);
  return {state: "Running", devices: [toDevice(data.Self, true, now)].concat(peers)};
}
