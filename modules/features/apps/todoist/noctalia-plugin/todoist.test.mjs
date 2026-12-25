// Unit tests for todoist.js — the pure logic behind the noctalia plugin.
// Run with `node --test` (the plugin derivation does this in its checkPhase).
//
// todoist.js is a QML JavaScript resource (`.pragma library`, no exports), so
// it is evaluated in a vm context instead of imported as a module.
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {test} from "node:test";
import vm from "node:vm";

const src = readFileSync(new URL("./todoist.js", import.meta.url), "utf8")
  .replace(/^\.pragma library.*$/m, "");
const T = vm.createContext({});
vm.runInContext(src, T);

const task = (over = {}) => ({
  id: "1",
  content: "Task",
  description: "",
  priority: 1,
  due: null,
  projectId: "p-inbox",
  labels: [],
  url: "https://app.todoist.com/app/task/1",
  ...over,
});
const due = (date, extra = {}) => ({date, string: date, isRecurring: false, ...extra});
// vm contexts have their own Array prototype, so deepStrictEqual against a
// literal from this realm fails on prototype identity; JSON-roundtrip first.
const plain = (v) => JSON.parse(JSON.stringify(v));

test("parseTaskList reads td's paginated JSON", () => {
  const out = JSON.stringify({results: [task({id: "a"}), task({id: "b"})], nextCursor: null});
  assert.deepEqual(plain(T.parseTaskList(out).map((t) => t.id)), ["a", "b"]);
});

test("parseTaskList accepts a bare array and tolerates surrounding noise", () => {
  assert.equal(T.parseTaskList(JSON.stringify([task()])).length, 1);
  assert.equal(T.parseTaskList("\n" + JSON.stringify({results: []}) + "\n").length, 0);
});

test("parseTaskList normalizes missing optional fields", () => {
  const [t] = T.parseTaskList(JSON.stringify({results: [{id: "x", content: "Bare"}]}));
  assert.equal(t.priority, 1);
  assert.equal(t.due, null);
  assert.deepEqual(plain(t.labels), []);
  assert.equal(t.description, "");
  assert.equal(t.addedAt, "");
  assert.equal(t.childOrder, 0);
  assert.equal(t.parentId, "");
  assert.equal(t.sectionId, "");
});

test("parseTaskList skips a notice line printed before the JSON", () => {
  const out = "Update available: 5.5.0 → run `td update`\n" + JSON.stringify({results: [task()]});
  assert.equal(T.parseTaskList(out).length, 1);
});

test("parseTaskList throws on garbage so callers can surface the error", () => {
  assert.throws(() => T.parseTaskList("not json"));
});

test("parseProjects maps id to name", () => {
  const out = JSON.stringify({results: [{id: "p1", name: "Inbox"}, {id: "p2", name: "Work"}]});
  assert.deepEqual(plain(T.parseProjects(out)), {p1: "Inbox", p2: "Work"});
});

test("dueDay strips the time from floating and UTC datetimes", () => {
  assert.equal(T.dueDay(task({due: due("2026-10-16")})), "2026-10-16");
  assert.equal(T.dueDay(task({due: due("2026-10-16T14:30:00")})), "2026-10-16");
  assert.equal(T.dueDay(task()), "");
});

test("dueTime returns HH:MM only for timed tasks", () => {
  assert.equal(T.dueTime(task({due: due("2026-10-16T14:30:00")})), "14:30");
  assert.equal(T.dueTime(task({due: due("2026-10-16")})), "");
});

test("isOverdue compares calendar days, not instants", () => {
  const today = "2026-10-16";
  assert.equal(T.isOverdue(task({due: due("2026-10-15")}), today), true);
  assert.equal(T.isOverdue(task({due: due("2026-10-16T00:01:00")}), today), false);
  assert.equal(T.isOverdue(task({due: due("2026-10-17")}), today), false);
  assert.equal(T.isOverdue(task(), today), false);
});

test("addDays rolls over month boundaries", () => {
  assert.equal(T.addDays("2026-10-31", 1), "2026-11-01");
  assert.equal(T.addDays("2026-03-01", -1), "2026-02-28");
});

test("dueLabel uses relative words near today, a date otherwise", () => {
  const today = "2026-10-16"; // a Friday
  assert.equal(T.dueLabel(task({due: due("2026-10-16")}), today), "Today");
  assert.equal(T.dueLabel(task({due: due("2026-10-17")}), today), "Tomorrow");
  assert.equal(T.dueLabel(task({due: due("2026-10-15")}), today), "Yesterday");
  assert.equal(T.dueLabel(task({due: due("2026-10-20")}), today), "Tue");
  assert.equal(T.dueLabel(task({due: due("2026-11-30")}), today), "30 Nov");
  assert.equal(T.dueLabel(task({due: due("2027-01-05")}), today), "5 Jan 2027");
  assert.equal(T.dueLabel(task({due: due("2026-10-16T09:05:00")}), today), "Today 09:05");
  assert.equal(T.dueLabel(task(), today), "");
});

test("sortTasks: earlier day first, then timed before untimed, then priority", () => {
  const tasks = [
    task({id: "late", due: due("2026-10-17")}),
    task({id: "p4", due: due("2026-10-16"), priority: 1}),
    task({id: "p1", due: due("2026-10-16"), priority: 4}),
    task({id: "timed", due: due("2026-10-16T08:00:00"), priority: 1}),
    task({id: "nodate"}),
  ];
  assert.deepEqual(plain(T.sortTasks(tasks).map((t) => t.id)), ["timed", "p1", "p4", "late", "nodate"]);
});

test("buildRows(today) splits overdue from today with counted headers", () => {
  const today = "2026-10-16";
  const rows = T.buildRows("today", [
    task({id: "t", due: due("2026-10-16")}),
    task({id: "o", due: due("2026-10-14")}),
  ], today);
  assert.deepEqual(plain(rows.map((r) => (r.kind === "header" ? `# ${r.title} ${r.count}` : r.task.id))), [
    "# Overdue 1",
    "o",
    "# Today 1",
    "t",
  ]);
  assert.equal(rows[0].urgent, true);
  assert.equal(rows[2].urgent, false);
});

test("buildRows(today) omits empty sections and returns [] for nothing", () => {
  assert.deepEqual(plain(T.buildRows("today", [], "2026-10-16")), []);
  const rows = T.buildRows("today", [task({due: due("2026-10-16")})], "2026-10-16");
  assert.equal(rows[0].title, "Today");
});

test("buildRows(upcoming) groups per day", () => {
  const today = "2026-10-16";
  const rows = T.buildRows("upcoming", [
    task({id: "b", due: due("2026-10-18")}),
    task({id: "a", due: due("2026-10-17")}),
    task({id: "c", due: due("2026-10-18")}),
    task({id: "o", due: due("2026-10-01")}),
  ], today);
  assert.deepEqual(plain(rows.map((r) => (r.kind === "header" ? `# ${r.title}` : r.task.id))), [
    "# Overdue",
    "o",
    "# Tomorrow",
    "a",
    "# Sun 18 Oct",
    "b",
    "c",
  ]);
});

test("buildRows(inbox) shows the highest childOrder on top and has no headers", () => {
  // Todoist gives a new task max+1, so this is newest first until something is moved.
  const rows = T.buildRows("inbox", [
    task({id: "old", childOrder: 1, addedAt: "2026-11-04T00:00:00Z"}),
    task({id: "new", childOrder: 9, addedAt: "2026-10-01T00:00:00Z", due: due("2026-10-10")}),
  ], "2026-10-16");
  assert.deepEqual(plain(rows.map((r) => r.kind + ":" + r.task.id)), ["task:new", "task:old"]);
});

test("buildRows(inbox) keeps Todoist's order for tasks without childOrder", () => {
  const rows = T.buildRows("inbox", [task({id: "z"}), task({id: "a"})], "2026-10-16");
  assert.deepEqual(plain(rows.map((r) => r.task.id)), ["z", "a"]);
});

// Top to bottom, as the Inbox shows them.
const ordered = (...pairs) => pairs.map(([id, childOrder]) => task({id, childOrder}));

test("reorderPlan writes only the moved task when there is a gap", () => {
  const tasks = ordered(["a", 9], ["b", 5], ["c", 2]);
  assert.deepEqual(plain(T.reorderPlan(tasks, 2, 1)), [{id: "c", order: 6}]);
});

test("reorderPlan moves to the very top and the very bottom in one write", () => {
  const tasks = ordered(["a", 9], ["b", 5], ["c", 2]);
  assert.deepEqual(plain(T.reorderPlan(tasks, 2, 0)), [{id: "c", order: 10}]);
  assert.deepEqual(plain(T.reorderPlan(tasks, 0, 2)), [{id: "a", order: 0}]);
});

test("reorderPlan pushes tasks up only as far as it needs room", () => {
  const tasks = ordered(["top", 9], ["a", 3], ["b", 2], ["c", 1], ["d", 0]);
  // d lands between b and c: c stays, d takes 2, b and a move up, top has room.
  assert.deepEqual(plain(T.reorderPlan(tasks, 4, 3)), [
    {id: "b", order: 3},
    {id: "a", order: 4},
    {id: "d", order: 2},
  ].sort((x, y) => x.order - y.order));
});

test("reorderPlan always yields strictly falling orders, even from ties", () => {
  const tasks = ordered(["a", 2], ["b", 2], ["c", 2], ["d", 0]);
  const plan = plain(T.reorderPlan(tasks, 3, 1));
  const after = new Map(tasks.map((t) => [t.id, t.childOrder]));
  plan.forEach((c) => after.set(c.id, c.order));
  const shown = ["a", "d", "b", "c"].map((id) => after.get(id));
  shown.slice(1).forEach((v, i) => assert.ok(v < shown[i], `${shown} must fall`));
  assert.ok(Math.min(...shown) >= 0);
});

test("reorderPlan is empty when the task stays where it was", () => {
  assert.deepEqual(plain(T.reorderPlan(ordered(["a", 2], ["b", 1]), 1, 1)), []);
});

test("applyOrders changes childOrder and leaves other tasks alone", () => {
  const out = T.applyOrders(ordered(["a", 2], ["b", 1]), [{id: "b", order: 7}]);
  assert.deepEqual(plain(out.map((t) => [t.id, t.childOrder])), [["a", 2], ["b", 7]]);
});

test("gapToIndex maps a drop gap to the moved task's final index", () => {
  assert.equal(T.gapToIndex(1, 0), 0);
  assert.equal(T.gapToIndex(1, 1), 1);
  assert.equal(T.gapToIndex(1, 2), 1);
  assert.equal(T.gapToIndex(1, 3), 2);
});

test("canReorder refuses subtasks and sections, whose order is per parent", () => {
  assert.equal(T.canReorder([task(), task()]), true);
  assert.equal(T.canReorder([task(), task({parentId: "p"})]), false);
  assert.equal(T.canReorder([task({sectionId: "s"})]), false);
});

test("orderArgs binds the value to the flag", () => {
  assert.deepEqual(plain(T.orderArgs({id: "9", order: 3})), ["task", "update", "id:9", "--order=3", "--json"]);
});

test("sortTasks puts the newest first among otherwise equal tasks", () => {
  const tasks = [
    task({id: "old", due: due("2026-10-16"), addedAt: "2026-10-01T00:00:00Z"}),
    task({id: "new", due: due("2026-10-16"), addedAt: "2026-10-02T00:00:00Z"}),
  ];
  assert.deepEqual(plain(T.sortTasks(tasks).map((t) => t.id)), ["new", "old"]);
});

test("sameTasks spots any change but ignores a repeated fetch", () => {
  const a = [task({id: "a"})];
  assert.equal(T.sameTasks(a, [task({id: "a"})]), true);
  assert.equal(T.sameTasks(a, [task({id: "a", content: "Edited"})]), false);
  assert.equal(T.sameTasks(a, []), false);
});

test("taskClipboardText is the raw title and description", () => {
  assert.equal(T.taskClipboardText(task({content: "Read [docs](https://x.y)"})), "Read [docs](https://x.y)");
  assert.equal(T.taskClipboardText(task({content: "Title", description: "## Why\nBecause"})), "Title\n\n## Why\nBecause");
});

test("updateTaskArgs sends only what changed", () => {
  const t = task({id: "9", content: "Old", description: "Desc"});
  assert.deepEqual(plain(T.updateTaskArgs(t, "New", "Desc")), ["task", "update", "id:9", "--content=New", "--json"]);
  assert.deepEqual(plain(T.updateTaskArgs(t, "Old", "Other")), ["task", "update", "id:9", "--description=Other", "--json"]);
  assert.equal(T.updateTaskArgs(t, " Old ", "Desc\n"), null);
});

test("updateTaskArgs binds values with = so a leading dash stays text", () => {
  const t = task({id: "9", content: "Old"});
  assert.deepEqual(plain(T.updateTaskArgs(t, "-5 kg", "- item")),
    ["task", "update", "id:9", "--content=-5 kg", "--description=- item", "--json"]);
});

test("updateTaskArgs clears a description through --stdin", () => {
  // td drops an empty --description, and the API rejects it on its own.
  const t = task({id: "9", content: "Old", description: "Desc"});
  assert.deepEqual(plain(T.updateTaskArgs(t, "Old", "  ")), ["task", "update", "id:9", "--stdin", "--json"]);
});

test("updateTaskArgs refuses an empty title", () => {
  assert.equal(T.updateTaskArgs(task({content: "Old"}), "  ", "New"), null);
});

test("changedFields names the edited fields, null when there are none", () => {
  const t = task({content: "Old", description: "Desc"});
  assert.deepEqual(plain(T.changedFields(t, " New ", "Desc\n")), {content: "New"});
  assert.deepEqual(plain(T.changedFields(t, "Old", "")), {description: ""});
  assert.equal(T.changedFields(t, "Old", "Desc"), null);
  assert.equal(T.changedFields(t, " ", "Other"), null);
});

test("patchTask shows an edit, and a rollback leaves newer values alone", () => {
  const tasks = [task({id: "a", content: "Old", description: "D"}), task({id: "b", content: "Old"})];
  const edited = T.patchTask(tasks, "a", {content: "New", description: "E"});
  assert.deepEqual(plain(edited.map((t) => t.content)), ["New", "Old"]);
  assert.equal(tasks[0].content, "Old");
  assert.deepEqual(plain(T.patchTask(edited, "a", {content: "Old", description: "D"}, {content: "New", description: "E"})), plain(tasks));
  const newer = T.patchTask(edited, "a", {content: "Newer"});
  const back = T.patchTask(newer, "a", {content: "Old", description: "D"}, {content: "New", description: "E"});
  assert.deepEqual([back[0].content, back[0].description], ["Newer", "D"]);
});

test("provisionalTask puts the typed text on top of the Inbox", () => {
  const inbox = [task({id: "a", childOrder: 4}), task({id: "b", childOrder: 9})];
  const row = T.provisionalTask(" Buy milk tomorrow p1 @home ", inbox, 7);
  assert.equal(row.content, "Buy milk tomorrow p1 @home");
  assert.equal(row.due, null);
  assert.equal(T.isProvisional(row), true);
  assert.equal(T.isProvisional(inbox[0]), false);
  assert.equal(T.buildRows("inbox", [...inbox, row], "2026-12-25")[0].key, row.id);
  assert.equal(T.canReorder([...inbox, row]), false);
  assert.equal(T.countActive([...inbox, row], [], {}, "2026-12-25").total, 3);
});

test("provisionalTask stays out when a #project may take the task elsewhere", () => {
  assert.equal(T.provisionalTask("Buy milk #Shopping", [], 1), null);
  assert.equal(T.provisionalTask("#Shopping milk", [], 1), null);
  assert.equal(T.provisionalTask("Learn C# today", [], 1).childOrder, 1);
});

test("settleAdd swaps the provisional row for the created task, or drops it", () => {
  const inbox = [task({id: "a", childOrder: 1})];
  const row = T.provisionalTask("Milk today", inbox, 1);
  const created = task({id: "n", content: "Milk", due: due("2026-12-25")});
  const done = T.settleAdd([row, ...inbox], row.id, created);
  assert.deepEqual(plain(done.map((t) => [t.id, t.content, t.childOrder])), [["n", "Milk", 2], ["a", "Task", 1]]);
  assert.deepEqual(plain(T.settleAdd([row, ...inbox], row.id, null)), plain(inbox));
});

test("addDated adds a created task only to a view that covers its day", () => {
  const ids = (created) => plain(T.addDated([task({id: "a"})], created, "2026-12-25").map((t) => t.id));
  assert.deepEqual(ids(task({id: "n", due: due("2026-12-25T10:00:00")})), ["a", "n"]);
  assert.deepEqual(ids(task({id: "n", due: due("2026-12-26")})), ["a"]);
  assert.deepEqual(ids(task({id: "n"})), ["a"]);
  assert.deepEqual(ids(task({id: "n", due: due("2026-12-25"), responsibleUid: "u"})), ["a"]);
});

test("writeError warns that a timed-out write may have gone through", () => {
  assert.match(T.writeError(T.TIMED_OUT, "No answer from td in 30 s"), /^No answer from td in 30 s\. .*check the list/);
  assert.equal(T.writeError(1, "fetch failed"), "fetch failed");
});

test("priorityColor follows Todoist's palette (API 4 == p1)", () => {
  assert.equal(T.priorityColor(4), "#d1453b");
  assert.equal(T.priorityColor(3), "#eb8909");
  assert.equal(T.priorityColor(2), "#246fe0");
  assert.equal(T.priorityColor(1), "");
});

test("plainText strips the markdown Todoist allows in titles", () => {
  assert.equal(T.plainText("Read [the docs](https://x.y) **now**"), "Read the docs now");
  assert.equal(T.plainText("`code` and __bold__ and *it*"), "code and bold and it");
  assert.equal(T.plainText("2 * 3 = 6"), "2 * 3 = 6");
});

test("descriptionLines drops blank lines and markdown block markers", () => {
  const d = "## Kontekst\n\nZ rozmowy o **CI**.\n- matrix\n* [cachix](https://cachix.org)\n- [ ] sprawdzić\n> cytat\n2. drugi";
  assert.deepEqual(plain(T.descriptionLines(d)),
    ["Kontekst", "Z rozmowy o CI.", "• matrix", "• cachix", "• sprawdzić", "cytat", "2. drugi"]);
});

test("descriptionLines is empty for a missing or blank description", () => {
  assert.deepEqual(plain(T.descriptionLines("")), []);
  assert.deepEqual(plain(T.descriptionLines(" \n\t\n")), []);
  assert.deepEqual(plain(T.descriptionLines(undefined)), []);
});

test("descriptionPreview is the first meaningful line", () => {
  assert.equal(T.descriptionPreview("\n\n# Repo: ~/.config/nix-config\nreszta"), "Repo: ~/.config/nix-config");
  assert.equal(T.descriptionPreview(""), "");
});

test("descriptionFull keeps every line, one per row", () => {
  assert.equal(T.descriptionFull("pierwsza\n\n- druga\n"), "pierwsza\n• druga");
});

test("quickAddArgs ends option parsing so a leading dash stays content", () => {
  assert.deepEqual(plain(T.quickAddArgs("  -5 kg by Friday ")), ["add", "--json", "--", "-5 kg by Friday"]);
  assert.equal(T.quickAddArgs("   "), null);
});

test("describeError flags a missing token as an auth problem", () => {
  const e = T.describeError(1, "No API token found. Set TODOIST_API_TOKEN or run `td auth login`.\n");
  assert.equal(e.needsAuth, true);
  const net = T.describeError(1, "Error: getaddrinfo ENOTFOUND api.todoist.com\n");
  assert.equal(net.needsAuth, false);
  assert.match(net.message, /ENOTFOUND/);
  assert.match(T.describeError(2, "").message, /exit code 2/);
});

test("describeError reads the JSON error td prints in --json mode", () => {
  const stderr = JSON.stringify({
    error: {code: "NO_TOKEN", message: "No API token found. Set TODOIST_API_TOKEN or run `td auth login`.", hints: []},
  });
  const e = T.describeError(1, stderr + "\n");
  assert.equal(e.needsAuth, true);
  assert.equal(e.message, "No API token found. Set TODOIST_API_TOKEN or run `td auth login`.");
  const other = T.describeError(1, JSON.stringify({error: {code: "TASK_NOT_FOUND", message: "Task id:9 not found."}}));
  assert.equal(other.needsAuth, false);
  assert.equal(other.message, "Task id:9 not found.");
});

test("countActive counts today+overdue minus tasks being completed", () => {
  const today = "2026-10-16";
  const tasks = [
    task({id: "a", due: due("2026-10-16")}),
    task({id: "b", due: due("2026-10-10")}),
    task({id: "c", due: due("2026-10-20")}),
  ];
  assert.deepEqual(plain(T.countActive([], tasks, {}, today)), {total: 2, overdue: 1});
  assert.deepEqual(plain(T.countActive([], tasks, {b: true}, today)), {total: 1, overdue: 0});
});

test("countActive counts every inbox task, dated or not", () => {
  const today = "2026-10-16";
  const inbox = [task({id: "i1"}), task({id: "i2", due: due("2026-10-30")})];
  assert.deepEqual(plain(T.countActive(inbox, [], {}, today)), {total: 2, overdue: 0});
  assert.deepEqual(plain(T.countActive(inbox, [], {i1: true}, today)), {total: 1, overdue: 0});
});

test("countActive counts an inbox task due today once", () => {
  const today = "2026-10-16";
  const shared = task({id: "s", due: due("2026-10-12")});
  const inbox = [shared, task({id: "i"})];
  const todayList = [shared, task({id: "t", due: due("2026-10-16"), projectId: "p-work"})];
  assert.deepEqual(plain(T.countActive(inbox, todayList, {}, today)), {total: 3, overdue: 1});
});
