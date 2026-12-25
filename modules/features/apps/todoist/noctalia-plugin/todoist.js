.pragma library

// Pure logic for the Todoist noctalia plugin: parse `td` JSON output and shape
// it for the panel. No QML/Quickshell imports here, so todoist.test.mjs can run
// it under plain node. Keep top-level names as `function`/`var` declarations —
// the test harness reads them off a vm context, where `const`/`let` would hide.

var WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// Todoist API priorities run backwards: 4 is p1 (urgent), 1 is p4 (none).
var PRIORITY_COLORS = {4: "#d1453b", 3: "#eb8909", 2: "#246fe0"};

// ── parsing ────────────────────────────────────────────────────────────────

// `td … --json` prints {results, nextCursor}; accept a bare array as well.
// Parsing starts at the first line that opens JSON, so a notice td prints
// ahead of it can't break the panel.
function parseResults(stdout) {
  var text = String(stdout);
  var start = text.search(/^[\[{]/m);
  var data = JSON.parse(start > 0 ? text.slice(start) : text.trim());
  return Array.isArray(data) ? data : (data && data.results) || [];
}

function normalizeTask(t) {
  return {
    id: String(t.id),
    content: t.content || "",
    description: t.description || "",
    priority: typeof t.priority === "number" ? t.priority : 1,
    due: t.due || null,
    projectId: t.projectId || "",
    labels: t.labels || [],
    url: t.url || "",
    addedAt: t.addedAt || "",
    childOrder: t.childOrder || 0,
    parentId: t.parentId || "",
    sectionId: t.sectionId || "",
  };
}

function parseTaskList(stdout) {
  return parseResults(stdout).map(normalizeTask);
}

function parseProjects(stdout) {
  var byId = {};
  parseResults(stdout).forEach(function (p) {
    byId[String(p.id)] = p.name;
  });
  return byId;
}

// ── dates ──────────────────────────────────────────────────────────────────
// Due dates are "YYYY-MM-DD" or "YYYY-MM-DDTHH:MM:SS[Z]". All comparisons are
// on the calendar day string; day arithmetic goes through UTC so the host's
// time zone can't shift a date across midnight.

function pad(n) {
  return (n < 10 ? "0" : "") + n;
}

function localDate(d) {
  return d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate());
}

function parseDay(day) {
  var p = day.split("-").map(Number);
  return new Date(Date.UTC(p[0], p[1] - 1, p[2]));
}

function addDays(day, n) {
  var d = parseDay(day);
  d.setUTCDate(d.getUTCDate() + n);
  return d.getUTCFullYear() + "-" + pad(d.getUTCMonth() + 1) + "-" + pad(d.getUTCDate());
}

function dueDay(task) {
  return task.due && task.due.date ? String(task.due.date).split("T")[0] : "";
}

function dueTime(task) {
  var date = task.due && task.due.date ? String(task.due.date) : "";
  var m = date.match(/T(\d\d):(\d\d)/);
  return m ? m[1] + ":" + m[2] : "";
}

function isOverdue(task, today) {
  var day = dueDay(task);
  return day !== "" && day < today;
}

function shortDate(day, today) {
  var d = parseDay(day);
  var s = d.getUTCDate() + " " + MONTHS[d.getUTCMonth()];
  return day.slice(0, 4) === today.slice(0, 4) ? s : s + " " + d.getUTCFullYear();
}

function relativeDay(day, today) {
  if (day === today)
    return "Today";
  if (day === addDays(today, 1))
    return "Tomorrow";
  if (day === addDays(today, -1))
    return "Yesterday";
  return "";
}

// Compact label for a task row: "Today", "Tue", "30 Nov", plus "HH:MM".
function dueLabel(task, today) {
  var day = dueDay(task);
  if (!day)
    return "";
  var label = relativeDay(day, today);
  if (!label)
    label = day > today && day <= addDays(today, 6) ? WEEKDAYS[parseDay(day).getUTCDay()] : shortDate(day, today);
  var time = dueTime(task);
  return time ? label + " " + time : label;
}

// Section header for the Upcoming view: "Tomorrow", "Sun 18 Oct".
function dayHeader(day, today) {
  return relativeDay(day, today) || WEEKDAYS[parseDay(day).getUTCDay()] + " " + shortDate(day, today);
}

// ── shaping ────────────────────────────────────────────────────────────────

// Newest first by addedAt (ISO, so strings compare in time order). 0 when equal
// or unknown, which lets the caller's index tie-break keep Todoist's own order.
function compareNewest(a, b) {
  return a.addedAt === b.addedAt ? 0 : a.addedAt < b.addedAt ? 1 : -1;
}

// The Inbox runs against Todoist's own order: a new task gets max+1 from any
// client, so it lands on top here, and a manual move is stored in Todoist.
function inboxOrder(tasks) {
  return tasks.map(function (t, i) {
    return {t: t, i: i};
  }).sort(function (a, b) {
    return b.t.childOrder - a.t.childOrder || a.i - b.i;
  }).map(function (x) {
    return x.t;
  });
}

// Earlier day first; within a day timed tasks first (by time), then by
// priority, then newest first; undated last.
function sortTasks(tasks) {
  return tasks.map(function (t, i) {
    return {t: t, i: i};
  }).sort(function (a, b) {
    var da = dueDay(a.t) || "9999-99-99";
    var db = dueDay(b.t) || "9999-99-99";
    if (da !== db)
      return da < db ? -1 : 1;
    var ta = dueTime(a.t);
    var tb = dueTime(b.t);
    if (ta !== tb)
      return !ta ? 1 : !tb ? -1 : ta < tb ? -1 : 1;
    if (a.t.priority !== b.t.priority)
      return b.t.priority - a.t.priority;
    return compareNewest(a.t, b.t) || a.i - b.i;
  }).map(function (x) {
    return x.t;
  });
}

function header(title, count, urgent) {
  return {kind: "header", key: "h:" + title, title: title, count: count, urgent: urgent};
}

function taskRow(task) {
  return {kind: "task", key: task.id, task: task};
}

// Flatten a view into ListView rows: headers interleaved with tasks.
//   today    — Overdue / Today
//   upcoming — Overdue, then one group per day
//   inbox    — inboxOrder, no headers
function buildRows(view, tasks, today) {
  if (view === "inbox")
    return inboxOrder(tasks).map(taskRow);

  var sorted = sortTasks(tasks);
  var groups = [];
  var byTitle = {};
  sorted.forEach(function (t) {
    var title;
    if (isOverdue(t, today))
      title = "Overdue";
    else if (view === "today")
      title = "Today";
    else
      title = dayHeader(dueDay(t), today);
    if (!byTitle[title]) {
      byTitle[title] = {title: title, tasks: []};
      groups.push(byTitle[title]);
    }
    byTitle[title].tasks.push(t);
  });

  var rows = [];
  groups.forEach(function (g) {
    rows.push(header(g.title, g.tasks.length, g.title === "Overdue"));
    g.tasks.forEach(function (t) {
      rows.push(taskRow(t));
    });
  });
  return rows;
}

// ── moving tasks ───────────────────────────────────────────────────────────

// childOrder is per parent and section, so a flat list can't express those.
function canReorder(tasks) {
  return tasks.every(function (t) {
    return !t.parentId && !t.sectionId && !isProvisional(t);
  });
}

// A drop lands in the gap before row `gap`; taking the task out first shifts
// every gap below it up by one.
function gapToIndex(from, gap) {
  return gap > from ? gap - 1 : gap;
}

// The childOrder writes that move tasks[from] to index `to`, tasks being top to
// bottom. Orders must fall going down and td only sets one raw value at a time,
// so walk up from the bottom: the moved task takes the lowest free value, and
// anything above it keeps its order unless it has to make room.
function reorderPlan(tasks, from, to) {
  if (from === to)
    return [];
  var list = tasks.slice();
  var moved = list.splice(from, 1)[0];
  list.splice(to, 0, moved);
  var plan = [];
  var floor = -1;
  for (var i = list.length - 1; i >= 0; i--) {
    var t = list[i];
    var order = t === moved ? floor + 1 : Math.max(t.childOrder, floor + 1);
    if (order !== t.childOrder)
      plan.push({id: t.id, order: order});
    floor = order;
  }
  return plan;
}

function applyOrders(tasks, plan) {
  return tasks.map(function (t) {
    var change = plan.filter(function (c) {
      return c.id === t.id;
    })[0];
    return change ? Object.assign({}, t, {childOrder: change.order}) : t;
  });
}

// ── showing writes before Todoist confirms them ───────────────────────────

var PROVISIONAL = "new-";

function isProvisional(task) {
  return task.id.indexOf(PROVISIONAL) === 0;
}

// The Inbox row shown while `td add` runs: the text as typed, because only the
// server can parse the dates and labels in it. Null when the text may name a
// #project, since the task then need not end up in the Inbox.
function provisionalTask(text, inboxTasks, stamp) {
  if (/(^|\s)#\S/.test(text))
    return null;
  var top = inboxTasks.reduce(function (max, t) {
    return Math.max(max, t.childOrder);
  }, 0);
  return normalizeTask({id: PROVISIONAL + stamp, content: String(text).trim(), childOrder: top + 1});
}

// The provisional row becomes the created task in place, or goes away when
// there is none. `td add` prints no childOrder, so the row keeps its own.
function settleAdd(tasks, provisionalId, created) {
  var next = [];
  tasks.forEach(function (t) {
    if (t.id !== provisionalId)
      next.push(t);
    else if (created)
      next.push(Object.assign(normalizeTask(created), {childOrder: t.childOrder}));
  });
  return next;
}

// Adds a created task to a dated view that runs up to `lastDay`. `td` leaves out
// tasks assigned to others; whose an assigned one is, only the refetch can tell.
function addDated(tasks, created, lastDay) {
  var day = dueDay(created);
  if (!day || day > lastDay || created.responsibleUid)
    return tasks;
  return tasks.concat([normalizeTask(created)]);
}

// Sets `fields` on one task. With `expected`, only the fields that still hold
// that value: a rollback must not undo something newer.
function patchTask(tasks, id, fields, expected) {
  return tasks.map(function (t) {
    if (t.id !== id)
      return t;
    var next = Object.assign({}, t);
    Object.keys(fields).forEach(function (k) {
      if (!expected || t[k] === expected[k])
        next[k] = fields[k];
    });
    return next;
  });
}

// A refetch that changed nothing must not hand the ListView a new array: that
// rebuilds every row, which drops the scroll position and any text selection.
function sameTasks(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

// Bar count: everything in the Inbox (dated or not) plus whatever is due today
// or overdue elsewhere — each task once, tasks mid-completion excluded.
function countActive(inboxTasks, todayTasks, completing, today) {
  var seen = {};
  var total = 0;
  var overdue = 0;
  function add(t) {
    if (seen[t.id] || completing[t.id])
      return;
    seen[t.id] = true;
    total++;
    if (isOverdue(t, today))
      overdue++;
  }
  inboxTasks.forEach(add);
  todayTasks.forEach(function (t) {
    var day = dueDay(t);
    if (day && day <= today)
      add(t);
  });
  return {total: total, overdue: overdue};
}

function priorityColor(priority) {
  return PRIORITY_COLORS[priority] || "";
}

// Titles may carry Todoist markdown; the panel renders plain text.
function plainText(content) {
  return String(content)
    .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/\*\*(.+?)\*\*/g, "$1")
    .replace(/__(.+?)__/g, "$1")
    .replace(/`([^`]*)`/g, "$1")
    .replace(/\*(\S(?:.*?\S)?)\*/g, "$1");
}

// Descriptions are Todoist markdown too, block-level included. The panel shows
// them as plain lines: headings and quotes lose their markers, list items and
// checklist items become "• ", blank lines go.
function descriptionLines(description) {
  return String(description || "").split("\n").map(function (line) {
    var l = line.trim()
      .replace(/^#{1,6}\s+/, "")
      .replace(/^>\s*/, "")
      .replace(/^[-*+]\s+(\[[ xX]\]\s+)?/, "• ");
    return plainText(l);
  }).filter(function (l) {
    return l !== "";
  });
}

function descriptionPreview(description) {
  return descriptionLines(description)[0] || "";
}

function descriptionFull(description) {
  return descriptionLines(description).join("\n");
}

// What the row's copy button puts on the clipboard: the markdown as written, so
// links keep their URLs.
function taskClipboardText(task) {
  return task.description ? task.content + "\n\n" + task.description : task.content;
}

// ── td invocation ──────────────────────────────────────────────────────────

// `--` stops option parsing, so content like "-5 kg" isn't read as a flag.
function quickAddArgs(text) {
  var trimmed = String(text).trim();
  return trimmed ? ["add", "--json", "--", trimmed] : null;
}

// The edited fields that differ from the task; null if none do or the title is
// empty.
function changedFields(task, content, description) {
  var title = String(content).trim();
  var desc = String(description).trim();
  if (!title)
    return null;
  var changes = {};
  if (title !== task.content.trim())
    changes.content = title;
  if (desc !== task.description.trim())
    changes.description = desc;
  return Object.keys(changes).length ? changes : null;
}

// `td task update` for changedFields. Values are bound with `=`, so a leading dash isn't read
// as a flag. An empty description has to go through stdin: td drops an empty
// --description. runTd closes stdin, so td reads EOF, i.e. "".
function updateTaskArgs(task, content, description) {
  var changes = changedFields(task, content, description);
  if (!changes)
    return null;
  var args = ["task", "update", "id:" + task.id];
  if (changes.content !== undefined)
    args.push("--content=" + changes.content);
  if (changes.description !== undefined)
    args.push(changes.description ? "--description=" + changes.description : "--stdin");
  return args.concat(["--json"]);
}

function orderArgs(change) {
  return ["task", "update", "id:" + change.id, "--order=" + change.order, "--json"];
}

// The exit code Main passes on for a td it killed for not answering.
var TIMED_OUT = -1;

// describeError for writes: one that was cut off may have been carried out.
function writeError(exitCode, stderr) {
  var message = describeError(exitCode, stderr).message;
  return exitCode === TIMED_OUT ? message + ". It may still have reached Todoist: check the list before retrying." : message;
}

// In --json mode td reports failures as {"error":{"code","message"}} on
// stderr; plain-text stderr is handled too.
function describeError(exitCode, stderr) {
  var text = String(stderr || "").trim();
  var code = "";
  try {
    var err = JSON.parse(text).error;
    if (err && err.message) {
      text = err.message;
      code = err.code || "";
    }
  } catch (e) {}
  var needsAuth = code === "NO_TOKEN" || /no api token|auth login|\b401\b|unauthori[sz]ed|invalid token/i.test(text);
  var first = text.split("\n").filter(function (l) {
    return l.trim() !== "";
  })[0] || "";
  var message = first ? first.slice(0, 200) : "td failed (exit code " + exitCode + ")";
  return {needsAuth: needsAuth, message: message};
}
