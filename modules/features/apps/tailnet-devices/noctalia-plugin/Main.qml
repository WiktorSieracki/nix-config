import QtQuick
import Quickshell
import Quickshell.Io
import qs.Services.UI
import "devices.js" as Devices

Item {
  id: root

  property var pluginApi: null

  // Tailscale's BackendState, or "Unavailable" when the daemon can't be asked.
  property string backendState: "Starting"
  property var devices: []
  readonly property var onlineDevices: devices.filter(d => d.online)
  readonly property var offlineDevices: devices.filter(d => !d.online)

  // wake-desktop is its own feature; the button only shows where it exists.
  property bool wakeAvailable: false
  readonly property bool waking: wakeProcess.running

  // Set from the shutdown request until the desktop drops off the tailnet.
  property bool shuttingDown: false

  // { tailnet name: {level, charging, low} }. Only the A71 is readable: it runs
  // sshd in Termux (see the wake-on-lan notes).
  readonly property string batteryHost: "galaxy-a71"
  property var batteries: ({})

  function refresh() {
    if (!statusProcess.running)
      statusProcess.running = true;
  }

  function wake() {
    if (!wakeProcess.running)
      wakeProcess.running = true;
  }

  function shutDown() {
    if (powerOffProcess.running)
      return;
    root.shuttingDown = true;
    shutdownTimeout.restart();
    powerOffProcess.running = true;
  }

  function refreshBattery() {
    if (devices.some(d => d.host === batteryHost && d.online))
      batteryProcess.running = true;
    else
      batteries = {};
  }

  function copyIp(device) {
    Quickshell.execDetached(["@wlcopy@", device.ip]);
    ToastService.showNotice("IP copied", device.ip, "clipboard");
  }

  function ssh(device) {
    Quickshell.execDetached(["@terminal@", "-e", "ssh", device.host]);
  }

  Process {
    id: statusProcess
    command: ["@tailscale@", "status", "--json"]
    stdout: StdioCollector {
      id: statusOut
    }
    onExited: {
      try {
        var result = Devices.parseStatus(statusOut.text, Date.now());
        root.backendState = result.state;
        // Reassigning rebuilds every row in the panel; skip it when nothing
        // changed, so an open panel doesn't flicker on each poll.
        if (JSON.stringify(result.devices) !== JSON.stringify(root.devices))
          root.devices = result.devices;
        if (!root.devices.some(d => d.canPowerOff))
          root.shuttingDown = false;
        if (!batteryTimer.running)
          batteryTimer.start();
      } catch (e) {
        root.backendState = "Unavailable";
        root.devices = [];
      }
    }
  }

  Process {
    running: true
    command: ["sh", "-c", "command -v wake-desktop"]
    onExited: exitCode => root.wakeAvailable = exitCode === 0
  }

  Process {
    id: wakeProcess
    command: ["wake-desktop"]
    stderr: StdioCollector {
      id: wakeErr
    }
    onExited: exitCode => {
      if (exitCode === 0)
        ToastService.showNotice("Devices", "The desktop is up", "power");
      else
        ToastService.showError("Could not wake the desktop", wakeErr.text.trim(), "alert-circle");
      root.refresh();
    }
  }

  // Scheduled a moment ahead, so ssh returns cleanly before the network goes.
  Process {
    id: powerOffProcess
    command: ["@ssh@", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "desktopnixos", "sudo -n systemd-run --on-active=1 systemctl poweroff"]
    stderr: StdioCollector {
      id: powerOffErr
    }
    onExited: exitCode => {
      if (exitCode === 0)
        return;
      root.shuttingDown = false;
      ToastService.showError("Could not shut down the desktop", powerOffErr.text.trim(), "alert-circle");
    }
  }

  Timer {
    id: shutdownTimeout
    interval: 180000
    onTriggered: {
      if (root.shuttingDown)
        ToastService.showError("Devices", "The desktop is still up 3 minutes after the shutdown request", "alert-circle");
      root.shuttingDown = false;
    }
  }

  Process {
    id: batteryProcess
    command: ["@ssh@", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-p", "8022", root.batteryHost, "cd /sys/class/power_supply/battery && cat capacity status current_now"]
    stdout: StdioCollector {
      id: batteryOut
    }
    onExited: {
      var battery = Devices.parseBattery(batteryOut.text);
      root.batteries = battery ? {
        [root.batteryHost]: battery
      } : {};
    }
  }

  // Started by the first status, which says whether the phone is reachable.
  Timer {
    id: batteryTimer
    interval: 60000
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshBattery()
  }

  Timer {
    interval: root.pluginApi?.pluginSettings?.refreshInterval ?? 5000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  IpcHandler {
    target: "plugin:tailnet-devices"

    function togglePanel() {
      root.pluginApi.withCurrentScreen(screen => root.pluginApi.togglePanel(screen));
    }
  }
}
