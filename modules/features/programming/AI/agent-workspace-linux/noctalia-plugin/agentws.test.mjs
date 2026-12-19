// Unit tests for agentws.js — the pure logic behind the bar plugin.
// Run with `node --test` (the plugin derivation does this in its checkPhase).
//
// agentws.js is a QML JavaScript resource (`.pragma library`, no exports), so
// it is evaluated in a vm context instead of imported as a module.
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {test} from "node:test";
import vm from "node:vm";

const src = readFileSync(new URL("./agentws.js", import.meta.url), "utf8")
  .replace(/^\.pragma library.*$/m, "");
const A = vm.createContext({});
vm.runInContext(src, A);

const ws = (over = {}) => ({id: "default", purpose: "Pinta demo", started: 1000, last: null, ...over});
const status = (workspaces, mode = "active", now = 1100) =>
  A.parseStatus(JSON.stringify({now, mode, workspaces}));

test("hidden while no workspace runs", () => {
  const s = A.summarize(status([]));
  assert.equal(s.visible, false);
  assert.equal(s.label, "");
});

test("a recent action means working", () => {
  const s = A.summarize(status([ws({last: {kind: "click", ts: 1095}})]));
  assert.equal(s.visible, true);
  assert.equal(s.state, "working");
  assert.equal(s.label, "agent working");
  assert.match(s.tooltip, /Pinta demo: working \(clicking, 5s ago\)/);
});

test("no action for a while means idle", () => {
  const s = A.summarize(status([ws({last: {kind: "type_text", ts: 1000}})]));
  assert.equal(s.state, "idle");
  assert.equal(s.rows[0].action, "typing");
  assert.equal(s.rows[0].actionAge, "1m ago");
});

test("the live control mode wins over activity", () => {
  const busy = [ws({last: {kind: "click", ts: 1099}})];
  assert.equal(A.summarize(status(busy, "paused")).state, "paused");
  assert.equal(A.summarize(status(busy, "read_only")).state, "read-only");
});

test("the busiest workspace sets the label, the count shows there are more", () => {
  const s = A.summarize(status([
    ws({id: "a", last: {kind: "click", ts: 900}}),
    ws({id: "b", purpose: "", last: {kind: "click", ts: 1099}}),
  ]));
  assert.equal(s.state, "working");
  assert.equal(s.label, "agent working ·2");
  assert.match(s.tooltip, /^Pinta demo: idle/m);
  assert.match(s.tooltip, /^b: working/m);
});

// The kinds the daemon actually wrote to events.jsonl during the Pinta demo.
test("the daemon's real event kinds read as plain actions", () => {
  assert.equal(A.describeAction("app_launch"), "launching an app");
  assert.equal(A.describeAction("drag"), "dragging");
  assert.equal(A.describeAction("type_text"), "typing");
  assert.equal(A.describeAction("active_window"), "checking the active window");
});

test("unknown action kinds are made readable", () => {
  assert.equal(A.describeAction("browser_search_results"), "browser search results");
  assert.equal(A.describeAction(""), "");
});

test("uptime and age formatting", () => {
  assert.equal(A.formatUptime(42), "42s");
  assert.equal(A.formatUptime(3 * 60), "3m");
  assert.equal(A.formatUptime(2 * 3600 + 5 * 60), "2h 5m");
  assert.equal(A.formatAge(-3), "0s ago");
  assert.equal(A.formatAge(7200), "2h ago");
});

test("parseStatus tolerates surrounding whitespace and missing fields", () => {
  const s = A.parseStatus("\n{}\n");
  assert.equal(s.mode, "active");
  assert.equal(s.workspaces.length, 0);
});
