import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Widgets

Item {
  id: root

  property var pluginApi: null
  readonly property var geometryPlaceholder: container
  readonly property bool allowAttach: true
  readonly property var main: pluginApi?.mainInstance

  property real contentPreferredWidth: 400 * Style.uiScaleRatio
  property real contentPreferredHeight: Math.min(700 * Style.uiScaleRatio, column.implicitHeight + Style.marginL * 2)
  property var menuDevice: null
  property bool shutDownArmed: false
  property double armedAt: 0

  anchors.fill: parent

  Component.onCompleted: {
    main?.refresh();
    main?.refreshBattery();
  }

  function requestShutDown() {
    if (shutDownArmed) {
      // A double click must not arm and confirm in one go.
      if (Date.now() - armedAt < 600)
        return;
      main?.shutDown();
      shutDownArmed = false;
    } else {
      shutDownArmed = true;
      armedAt = Date.now();
      disarm.restart();
    }
  }

  Timer {
    id: disarm
    interval: 4000
    onTriggered: root.shutDownArmed = false
  }

  function openMenu(device, item, x, y) {
    menuDevice = device;
    menu.openAtItem(item, x, y);
  }

  NContextMenu {
    id: menu
    parent: container
    model: [
      {
        "label": "Copy IP",
        "action": "copy-ip",
        "icon": "clipboard"
      },
      {
        "label": "SSH",
        "action": "ssh",
        "icon": "terminal",
        "visible": root.menuDevice?.canSsh ?? false
      }
    ]
    onTriggered: action => {
      if (action === "ssh") {
        root.main?.ssh(root.menuDevice);
        root.pluginApi?.closePanel(root.pluginApi.panelOpenScreen);
      } else {
        root.main?.copyIp(root.menuDevice);
      }
    }
  }

  component Section: ColumnLayout {
    id: section

    property string title: ""
    property color titleColor: Color.mPrimary
    property var devices: []

    Layout.fillWidth: true
    visible: devices.length > 0
    spacing: Style.marginS

    NText {
      text: section.title + " · " + section.devices.length
      pointSize: Style.fontSizeS
      font.weight: Style.fontWeightBold
      color: section.titleColor
    }

    Repeater {
      model: section.devices

      DeviceRow {
        id: row
        wakeAvailable: root.main?.wakeAvailable ?? false
        waking: root.main?.waking ?? false
        sleepPending: root.main?.sleepPending ?? false
        shuttingDown: root.main?.shuttingDown ?? false
        shutDownArmed: root.shutDownArmed
        battery: root.main?.batteries[modelData.host] ?? null
        onWakeRequested: root.main?.wake()
        onSleepRequested: root.main?.sleep()
        onShutDownRequested: root.requestShutDown()
        onMenuRequested: (x, y) => root.openMenu(modelData, row, x, y)
      }
    }
  }

  Rectangle {
    id: container
    anchors.fill: parent
    color: "transparent"

    Flickable {
      anchors.fill: parent
      anchors.margins: Style.marginL
      contentHeight: column.implicitHeight
      interactive: contentHeight > height
      boundsBehavior: Flickable.StopAtBounds
      clip: true

      ColumnLayout {
        id: column
        width: parent.width
        spacing: Style.marginL

        RowLayout {
          Layout.fillWidth: true

          NText {
            Layout.fillWidth: true
            text: "Devices"
            pointSize: Style.fontSizeXL
            font.weight: Style.fontWeightBold
          }

          NIconButton {
            icon: "refresh"
            baseSize: Style.baseWidgetSize * 0.8
            tooltipText: "Refresh"
            onClicked: {
              root.main?.refresh();
              root.main?.refreshBattery();
            }
          }
        }

        NText {
          Layout.fillWidth: true
          visible: root.main?.backendState !== "Running"
          text: root.main?.backendState === "NeedsLogin" ? "Tailscale is logged out. Run `tailscale up` to log in." : root.main?.backendState === "Stopped" ? "Tailscale is off. Run `tailscale up` to connect." : "Tailscale is not responding."
          color: Color.mOnSurfaceVariant
          wrapMode: Text.WordWrap
        }

        Section {
          title: "Online"
          devices: root.main?.onlineDevices ?? []
        }

        Section {
          title: "Asleep"
          titleColor: Color.mTertiary
          devices: root.main?.asleepDevices ?? []
        }

        Section {
          title: "Offline"
          titleColor: Color.mError
          devices: root.main?.offlineDevices ?? []
        }
      }
    }
  }
}
