import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Services.UI
import "agentws.js" as AgentWs

// State + I/O for the agent-workspace bar plugin. Everything goes through the
// helper script (agent-workspace-bar, built in agent-workspace-linux.nix),
// which wraps the agent-workspace-linux CLI and its runtime files. BarWidget
// and Panel only bind to the properties below and call the functions.
Item {
  id: root

  property var pluginApi: null

  // Store path substituted at build time, so the plugin never depends on
  // noctalia's PATH.
  readonly property string barBin: "@bar@"

  property var summary: AgentWs.summarize({
                                            "now": 0,
                                            "mode": "active",
                                            "workspaces": []
                                          })
  property string mode: "active"
  property string errorText: ""
  // workspace id -> local path of the latest preview frame
  property var frames: ({})
  // Bumped on every new frame so Image re-reads the same file name.
  property int frameVersion: 0

  readonly property bool visibleInBar: summary.visible
  readonly property bool paused: mode === "paused"

  Component {
    id: barProcess

    Process {
      id: proc
      property var callback: null
      stdout: StdioCollector {}
      stderr: StdioCollector {}
      onExited: function (exitCode) {
        if (proc.callback)
          proc.callback(exitCode, String(proc.stdout.text || ""), String(proc.stderr.text || ""));
        proc.destroy();
      }
    }
  }

  function run(args, callback) {
    var p = barProcess.createObject(root, {
                                      "command": [root.barBin].concat(args),
                                      "callback": callback
                                    });
    p.running = true;
  }

  property bool polling: false

  function refresh() {
    if (polling)
      return;
    polling = true;
    run(["status"], function (code, out, err) {
      root.polling = false;
      if (code !== 0) {
        root.errorText = err.trim() || ("status exited " + code);
        return;
      }
      try {
        var status = AgentWs.parseStatus(out);
      } catch (e) {
        root.errorText = "Unexpected status output: " + e;
        return;
      }
      root.mode = status.mode;
      root.summary = AgentWs.summarize(status);
      root.errorText = "";
    });
  }

  // Panel open: one fresh frame per running workspace.
  property bool capturing: false

  function captureFrames() {
    if (capturing || !summary.visible)
      return;
    var rows = summary.rows;
    var pending = rows.length;
    capturing = true;
    rows.forEach(function (row) {
      run(["frame", row.id], function (code, out) {
        if (code === 0) {
          var next = Object.assign({}, root.frames);
          next[row.id] = out.trim();
          root.frames = next;
        }
        pending -= 1;
        if (pending === 0) {
          root.capturing = false;
          root.frameVersion += 1;
        }
      });
    });
  }

  function setMode(m) {
    run(["mode", m], function (code, out, err) {
      if (code !== 0)
        ToastService.showError("Agent workspace", err.trim() || "could not change mode");
      root.refresh();
    });
  }

  function togglePause() {
    setMode(paused ? "active" : "paused");
  }

  function stop(id) {
    run(["stop", id], function (code, out, err) {
      if (code !== 0)
        ToastService.showError("Agent workspace", err.trim() || "could not stop " + id);
      root.refresh();
    });
  }

  // The full GPUI viewer, for when the preview is not enough. It opens as a
  // normal window on the current workspace, unfocused.
  function openViewer(id) {
    Quickshell.execDetached([root.barBin, "viewer", id]);
  }

  // Cheap: `workspace list` and two small files, no daemon IPC that would
  // show up in the agent's event log.
  Timer {
    interval: 2000
    running: root.pluginApi !== null
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // noctalia-ipc call plugin:agent-workspace getStatus
  IpcHandler {
    target: "plugin:agent-workspace"

    function togglePanel() {
      if (!root.pluginApi)
        return;
      root.pluginApi.withCurrentScreen(screen => {
                                         root.pluginApi.togglePanel(screen);
                                       });
    }

    function refresh() {
      root.refresh();
    }

    function getStatus(): string {
      return JSON.stringify({
                              "summary": root.summary,
                              "mode": root.mode,
                              "error": root.errorText
                            });
    }
  }
}
