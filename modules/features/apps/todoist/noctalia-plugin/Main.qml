import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Services.UI
import "todoist.js" as Todoist

// State + I/O for the Todoist plugin. Every read and write goes through the
// official `td` CLI; Todoist itself is the only store, so whatever is ticked
// here shows up on the phone on its next sync. BarWidget and Panel only bind
// to the properties below and call the functions.
Item {
  id: root

  property var pluginApi: null

  // Store paths substituted at build time (see todoist.nix), so the plugin
  // never depends on noctalia's PATH.
  readonly property string tdBin: "@td@"
  readonly property string appBin: "@todoistApp@"
  readonly property string wlCopyBin: "@wlCopy@"

  // Tasks per view, as returned by `td`.
  property var todayTasks: []
  property var upcomingTasks: []
  property var inboxTasks: []
  property var projects: ({})
  // id -> true while a completion is in flight or waiting to settle; ticking
  // again within the settle window undoes it.
  property var completing: ({})
  // view -> true while a fetch for it runs
  property var loadingViews: ({})
  // id -> true while an edit of that task is being saved
  property var saving: ({})
  // Adds, edits and moves show at once, so a fetch that overlaps one would put
  // the old state back for a moment. None starts while a write runs, one that was
  // already running is dropped (writeEpoch moved on), and the last write fetches.
  property int writes: 0
  property int writeEpoch: 0
  // What failed adds (text) and edits ({task, content, description}) were to
  // write, oldest first. Kept here because the panel may be closed by then; it
  // offers them again and removes each once it is resent or dismissed.
  property var failedAdds: []
  property var failedEdits: []

  property string errorText: ""
  property bool needsAuth: false
  property bool authInProgress: false
  property date lastSync

  property string today: Todoist.localDate(new Date())
  // Bar count = Inbox + due today/overdue anywhere, each task once.
  readonly property var counts: Todoist.countActive(inboxTasks, todayTasks, completing, today)
  readonly property int activeCount: counts.total
  readonly property int overdueCount: counts.overdue
  readonly property int inboxCount: Todoist.countActive(inboxTasks, [], completing, today).total
  readonly property int todayCount: Todoist.countActive([], todayTasks, completing, today).total
  readonly property string view: pluginApi?.pluginSettings?.view || "inbox"

  function tasksFor(v) {
    return v === "inbox" ? inboxTasks : v === "upcoming" ? upcomingTasks : todayTasks;
  }

  function isLoading(v) {
    return loadingViews[v] === true;
  }

  // ── td runner ───────────────────────────────────────────────────────────

  Component {
    id: tdProcess

    Process {
      id: proc
      property var callback: null
      property int timeout: 0
      stdout: StdioCollector {}
      stderr: StdioCollector {}
      onExited: exitCode => finish(exitCode, String(proc.stdout.text || ""), String(proc.stderr.text || ""))

      function finish(exitCode, out, err) {
        var done = proc.callback;
        if (!done)
          return;
        proc.callback = null;
        proc.destroy();
        done(exitCode, out, err);
      }

      // A hung td would otherwise keep its view "loading", and so never
      // refreshed again, until noctalia restarts.
      property Timer watchdog: Timer {
        interval: proc.timeout
        running: proc.timeout > 0
        onTriggered: {
          proc.signal(9);
          proc.finish(Todoist.TIMED_OUT, "", "No answer from td in " + proc.timeout / 1000 + " s");
        }
      }
    }
  }

  readonly property int tdTimeout: 30000

  // timeout: ms, 0 for none; tdTimeout by default
  function runTd(args, callback, timeout) {
    var p = tdProcess.createObject(root, {
                                     "command": [root.tdBin].concat(args),
                                     "callback": callback,
                                     "timeout": timeout ?? root.tdTimeout,
                                     "stdinEnabled": true
                                   });
    p.running = true;
    // Disabling closes the pipe. Left open, `td task update --stdin` never sees
    // EOF and hangs.
    p.stdinEnabled = false;
  }

  function setLoading(v, on) {
    var next = Object.assign({}, loadingViews);
    next[v] = on;
    loadingViews = next;
  }

  function handleError(exitCode, stderr) {
    var e = Todoist.describeError(exitCode, stderr);
    root.needsAuth = e.needsAuth;
    root.errorText = e.message;
    Logger.w("Todoist", "td failed:", e.message);
  }

  // ── reads ───────────────────────────────────────────────────────────────

  readonly property var viewArgs: ({
                                     // --full is what includes addedAt, the sort key for new tasks.
                                     "today": ["today", "--json", "--full", "--all"],
                                     "upcoming": ["upcoming", "7", "--json", "--full", "--all"],
                                     "inbox": ["inbox", "--json", "--full", "--all"]
                                   })

  function refresh(v) {
    v = v || "today";
    if (isLoading(v) || writes > 0)
      return;
    var epoch = writeEpoch;
    setLoading(v, true);
    runTd(viewArgs[v], function (code, out, err) {
      setLoading(v, false);
      if (code !== 0) {
        handleError(code, err);
        return;
      }
      if (epoch !== root.writeEpoch) {
        refresh(v);
        return;
      }
      try {
        var tasks = Todoist.parseTaskList(out);
      } catch (e) {
        root.errorText = "Unexpected output from td: " + e;
        return;
      }
      root.today = Todoist.localDate(new Date());
      if (Todoist.sameTasks(tasksFor(v), tasks)) {
        // Nothing to show; keep the rows, and with them scroll and selection.
      } else if (v === "today")
        root.todayTasks = tasks;
      else if (v === "upcoming")
        root.upcomingTasks = tasks;
      else
        root.inboxTasks = tasks;
      root.errorText = "";
      root.needsAuth = false;
      root.lastSync = new Date();
    });
  }

  function refreshProjects() {
    runTd(["project", "list", "--json", "--all"], function (code, out, err) {
      if (code !== 0)
        return; // the task fetches surface the same error
      try {
        root.projects = Todoist.parseProjects(out);
      } catch (e) {
        Logger.w("Todoist", "Could not parse projects:", e);
      }
    });
  }

  // The two views the bar count is built from.
  function refreshCounted() {
    refresh("inbox");
    refresh("today");
  }

  // Panel open / manual refresh: the counted views plus the visible one.
  function refreshAll() {
    refreshCounted();
    if (view === "upcoming")
      refresh(view);
    refreshProjects();
  }

  // ── writes ──────────────────────────────────────────────────────────────

  function beginWrite() {
    writes++;
    writeEpoch++;
  }

  function endWrite() {
    writes--;
    writeEpoch++;
    if (writes === 0)
      refreshAll();
  }

  function setCompleting(id, on) {
    var next = Object.assign({}, completing);
    if (on)
      next[id] = true;
    else
      delete next[id];
    completing = next;
  }

  function toggleTask(id) {
    if (completing[id]) {
      // Undo inside the settle window.
      setCompleting(id, false);
      runTd(["task", "uncomplete", "id:" + id], function (code, out, err) {
        if (code !== 0)
          ToastService.showError("Todoist", Todoist.writeError(code, err));
        settleTimer.restart();
      });
      return;
    }
    setCompleting(id, true);
    runTd(["task", "complete", "id:" + id], function (code, out, err) {
      if (code !== 0) {
        setCompleting(id, false);
        ToastService.showError("Todoist", Todoist.writeError(code, err));
        return;
      }
      settleTimer.restart();
    });
  }

  // Ticked tasks stay visible (struck through) for a moment so a misclick can
  // be undone, then a refresh drops them — or moves a recurring one to its
  // next date.
  Timer {
    id: settleTimer
    interval: 2500
    onTriggered: {
      if (root.writes > 0) {
        restart(); // no fetch would run, and the ticked rows would come back
        return;
      }
      root.completing = {};
      root.refreshAll();
    }
  }

  function addTask(text) {
    var args = Todoist.quickAddArgs(text);
    if (!args)
      return;
    var row = Todoist.provisionalTask(text, inboxTasks, Date.now());
    if (row)
      inboxTasks = [row].concat(inboxTasks);
    beginWrite();
    runTd(args, function (code, out, err) {
      var created = null;
      try {
        if (code === 0)
          // `td add` prints no addedAt, and without it the row would sort last.
          created = Object.assign({"addedAt": new Date().toISOString()}, JSON.parse(out.trim()));
      } catch (e) {}
      if (row)
        root.inboxTasks = Todoist.settleAdd(root.inboxTasks, row.id, created);
      if (created) {
        root.todayTasks = Todoist.addDated(root.todayTasks, created, root.today);
        root.upcomingTasks = Todoist.addDated(root.upcomingTasks, created, Todoist.addDays(root.today, 6));
      }
      root.endWrite();
      var where = created ? root.projects[created.projectId] : "";
      if (code !== 0) {
        ToastService.showError("Todoist", Todoist.writeError(code, err));
        root.failedAdds = root.failedAdds.concat([text]);
      } else
        ToastService.showNotice("Todoist", where ? "Added to " + where : "Task added");
    });
  }

  function patchShown(id, fields, expected) {
    inboxTasks = Todoist.patchTask(inboxTasks, id, fields, expected);
    todayTasks = Todoist.patchTask(todayTasks, id, fields, expected);
    upcomingTasks = Todoist.patchTask(upcomingTasks, id, fields, expected);
  }

  function setSaving(id, on) {
    var next = Object.assign({}, saving);
    next[id] = on;
    saving = next;
  }

  function updateTask(task, content, description) {
    var changes = Todoist.changedFields(task, content, description);
    if (!changes)
      return;
    patchShown(task.id, changes);
    setSaving(task.id, true);
    beginWrite();
    runTd(Todoist.updateTaskArgs(task, content, description), function (code, out, err) {
      if (code !== 0) {
        var before = {};
        Object.keys(changes).forEach(k => before[k] = task[k]);
        patchShown(task.id, before, changes);
        ToastService.showError("Todoist", Todoist.writeError(code, err));
      }
      setSaving(task.id, false);
      root.endWrite();
      if (code !== 0)
        root.failedEdits = root.failedEdits.concat([{
                                                      "task": task,
                                                      "content": content,
                                                      "description": description
                                                    }]);
    });
  }

  // Moves row `from` of the Inbox to index `to`. Shown at once; if a write fails
  // the refetch after the last one puts the real order back.
  function moveTask(from, to) {
    var shown = Todoist.inboxOrder(inboxTasks);
    var plan = Todoist.reorderPlan(shown, from, to);
    if (plan.length === 0)
      return;
    inboxTasks = Todoist.applyOrders(inboxTasks, plan);
    plan.forEach(function (change) {
      beginWrite();
      runTd(Todoist.orderArgs(change), function (code, out, err) {
        if (code !== 0)
          ToastService.showError("Todoist", Todoist.writeError(code, err));
        root.endWrite();
      });
    });
  }

  function copyTask(task) {
    Quickshell.execDetached([root.wlCopyBin, "--", Todoist.taskClipboardText(task)]);
    ToastService.showNotice("Todoist", "Copied");
  }

  function login() {
    if (authInProgress)
      return;
    authInProgress = true;
    runTd(["auth", "login"], function (code, out, err) {
      root.authInProgress = false;
      if (code !== 0) {
        handleError(code, err);
        return;
      }
      root.refreshAll();
    }, 0); // waits for the user in the browser
  }

  function openApp() {
    Quickshell.execDetached([root.appBin]);
  }

  // ── background refresh (keeps the bar count current) ────────────────────

  Timer {
    interval: Math.max(15000, pluginApi?.pluginSettings?.refreshInterval || 60000)
    running: root.pluginApi !== null
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshCounted()
  }

  // ── IPC ─────────────────────────────────────────────────────────────────
  // noctalia-ipc call plugin:todoist refresh   — e.g. after `td add` elsewhere

  IpcHandler {
    target: "plugin:todoist"

    function togglePanel() {
      if (!root.pluginApi)
        return;
      root.pluginApi.withCurrentScreen(screen => {
                                         root.pluginApi.togglePanel(screen);
                                       });
    }

    function refresh() {
      root.refreshAll();
    }

    function getCount(): string {
      return JSON.stringify({
                              "total": root.activeCount,
                              "inbox": root.inboxCount,
                              "today": root.todayCount,
                              "overdue": root.overdueCount,
                              "error": root.errorText
                            });
    }

    function getTasks(): string {
      return JSON.stringify({
                              "inbox": root.inboxTasks,
                              "today": root.todayTasks
                            });
    }
  }
}
