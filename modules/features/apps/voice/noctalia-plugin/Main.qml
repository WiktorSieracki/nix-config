import QtQuick
import Quickshell
import Quickshell.Io

// Listens to the voice service on its socket. `watch` brings one line of JSON
// at once, with all entries, and another for every change. Nothing is polled
// and nothing is stored here: the history is the service's own file.
Item {
  id: root

  property var pluginApi: null

  property string mode: "off"
  property int drawings: 0
  // id, time, who ("you" or "claude"), text, open
  readonly property alias entries: list
  // As many as the service keeps.
  readonly property int most: 200

  property bool running: false
  property var socket: null
  // What was typed and not sent, so that a click outside the panel loses nothing.
  property string draft: ""
  readonly property string look: running ? mode : "gone"
  readonly property bool active: ["listening", "thinking", "speaking", "confirming"].includes(look)
  readonly property var labels: ({
                                   "listening": "Listening",
                                   "thinking": "Thinking",
                                   "speaking": "Speaking",
                                   "confirming": "Yes or no?",
                                   "waiting": "Idle",
                                   "off": "Off",
                                   "gone": "Not running"
                                 })
  readonly property var icons: ({
                                  "listening": "ear",
                                  "thinking": "brain",
                                  "speaking": "volume",
                                  "confirming": "message-question",
                                  "waiting": "microphone",
                                  "off": "microphone-off",
                                  "gone": "microphone-off"
                                })
  readonly property string label: labels[look] ?? look
  readonly property string icon: icons[look] ?? "microphone"

  ListModel {
    id: list
  }

  function put(entry) {
    for (var i = list.count - 1; i >= 0 && list.get(i).id >= entry.id; i--) {
      if (list.get(i).id === entry.id) {
        list.setProperty(i, "text", entry.text);
        return;
      }
    }
    list.append(Object.assign({
                                "open": false
                              }, entry));
    if (list.count > most)
      list.remove(0, list.count - most);
  }

  function hear(line) {
    try {
      var news = JSON.parse(line);
    } catch (e) {
      return;
    }
    mode = news.state;
    drawings = news.drawings;
    if (news.entries) {
      list.clear();
      news.entries.forEach(put);
    }
    if (news.entry)
      put(news.entry);
  }

  function fold(index) {
    list.setProperty(index, "open", !list.get(index).open);
  }

  function foldAll() {
    for (var i = 0; i < list.count; i++)
      list.setProperty(i, "open", false);
  }

  function erase() {
    if (!running)
      return;
    socket.write("erase\n");
    socket.flush();
  }

  // Into the same conversation; the answer comes back as text.
  function write(text) {
    if (!running || !text.trim())
      return false;
    socket.write("write " + JSON.stringify(text) + "\n");
    socket.flush();
    return true;
  }

  Component {
    id: line

    Socket {
      path: Quickshell.env("XDG_RUNTIME_DIR") + "/voice.sock"
      parser: SplitParser {
        onRead: text => root.hear(text)
      }
      onConnectionStateChanged: {
        root.running = connected;
        if (connected) {
          write("watch\n");
          flush();
        } else {
          // Drawings go with the service.
          root.drawings = 0;
        }
      }
    }
  }

  // The service starts after the bar, or was restarted. A new socket each time:
  // one that failed once does not try again.
  function connect() {
    socket?.destroy();
    socket = line.createObject(root);
    socket.connected = true;
  }

  Timer {
    interval: 2000
    repeat: true
    running: !root.running
    triggeredOnStart: true
    onTriggered: root.connect()
  }

  // noctalia-ipc call plugin:voice getStatus
  IpcHandler {
    target: "plugin:voice"

    function togglePanel() {
      root.pluginApi?.withCurrentScreen(screen => root.pluginApi.togglePanel(screen));
    }

    function erase() {
      root.erase();
    }

    // Without the words that were said.
    function getStatus(): string {
      var open = [];
      for (var i = 0; i < list.count; i++) {
        if (list.get(i).open)
          open.push(list.get(i).id);
      }
      return JSON.stringify({
                              "look": root.look,
                              "drawings": root.drawings,
                              "entries": list.count,
                              "open": open
                            });
    }
  }
}
