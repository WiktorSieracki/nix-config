.pragma library

// Pure logic behind the agent-workspace bar plugin: turns the helper's status
// JSON into what the bar shows. No Qt imports, so agentws.test.mjs runs it
// under node in the derivation's checkPhase.

// An action within this many seconds counts as "working"; past it the agent
// is thinking, waiting for approval or done with the desktop.
var WORKING_WINDOW_S = 10;

function parseStatus(text) {
  var s = JSON.parse(String(text).trim());
  return {
    "now": Number(s.now) || 0,
    "mode": s.mode || "active",
    "workspaces": Array.isArray(s.workspaces) ? s.workspaces : []
  };
}

var ACTIONS = {
  "click": "clicking",
  "click_window": "clicking",
  "drag": "dragging",
  "drag_window": "dragging",
  "scroll": "scrolling",
  "scroll_window": "scrolling",
  "move_pointer": "moving the pointer",
  "move_pointer_window": "moving the pointer",
  "key": "pressing keys",
  "key_window": "pressing keys",
  "type_text": "typing",
  "type_window": "typing",
  "paste_text": "pasting",
  "paste_window": "pasting",
  "set_clipboard": "using the clipboard",
  "app_launch": "launching an app",
  "app_exit": "an app exited",
  "run_app": "running a command",
  "active_window": "checking the active window",
  "screenshot": "looking at the screen",
  "screenshot_window": "looking at a window",
  "observe": "looking at the screen",
  "list_windows": "looking at windows",
  "focus_window": "switching windows",
  "browser_navigate": "browsing",
  "browser_snapshot": "reading a page",
  "workspace_start": "starting up"
};

function describeAction(kind) {
  if (!kind)
    return "";
  return ACTIONS[kind] || String(kind).replace(/_/g, " ");
}

function formatAge(seconds) {
  if (seconds < 0)
    seconds = 0;
  if (seconds < 60)
    return seconds + "s ago";
  if (seconds < 3600)
    return Math.floor(seconds / 60) + "m ago";
  return Math.floor(seconds / 3600) + "h ago";
}

function formatUptime(seconds) {
  if (seconds < 60)
    return seconds + "s";
  var m = Math.floor(seconds / 60);
  if (m < 60)
    return m + "m";
  return Math.floor(m / 60) + "h " + (m % 60) + "m";
}

// One workspace → its row in the panel.
function describeWorkspace(ws, now, mode) {
  var last = ws.last || null;
  var age = last ? now - Number(last.ts) : null;
  var state;
  if (mode === "paused")
    state = "paused";
  else if (mode === "read_only")
    state = "read-only";
  else if (age !== null && age <= WORKING_WINDOW_S)
    state = "working";
  else
    state = "idle";
  return {
    "id": ws.id,
    "purpose": ws.purpose || "",
    "state": state,
    "action": last ? describeAction(last.kind) : "",
    "actionAge": age === null ? "" : formatAge(age),
    "uptime": ws.started ? formatUptime(Math.max(0, now - Number(ws.started))) : ""
  };
}

// The whole bar state. Hidden while no workspace runs: the capsule exists only
// while there is something to watch.
function summarize(status, now) {
  var t = now === undefined ? status.now : now;
  var rows = status.workspaces.map(function (ws) {
    return describeWorkspace(ws, t, status.mode);
  });
  if (rows.length === 0)
    return {
      "visible": false,
      "state": "none",
      "label": "",
      "tooltip": "",
      "rows": []
    };
  var rank = {
    "working": 3,
    "paused": 2,
    "read-only": 2,
    "idle": 1
  };
  var top = rows.reduce(function (a, b) {
    return rank[b.state] > rank[a.state] ? b : a;
  });
  var label = "agent " + top.state;
  if (rows.length > 1)
    label += " ·" + rows.length;
  var tooltip = rows.map(function (r) {
    var line = (r.purpose || r.id) + ": " + r.state;
    if (r.action)
      line += " (" + r.action + ", " + r.actionAge + ")";
    return line;
  }).join("\n");
  return {
    "visible": true,
    "state": top.state,
    "label": label,
    "tooltip": tooltip,
    "rows": rows
  };
}
