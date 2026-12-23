import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Services.UI
import qs.Widgets

Item {
  id: root

  property var pluginApi: null
  property ShellScreen screen
  property string widgetId: ""
  property string section: ""
  property int sectionWidgetIndex: -1
  property int sectionWidgetsCount: 0

  readonly property var main: pluginApi?.mainInstance
  readonly property bool running: main?.backendState === "Running"

  implicitWidth: row.implicitWidth + Style.marginM * 2
  implicitHeight: Style.capsuleHeight

  Rectangle {
    anchors.fill: parent
    radius: Style.radiusL
    color: mouse.containsMouse ? Qt.lighter(Style.capsuleColor, 1.3) : Style.capsuleColor

    RowLayout {
      id: row
      anchors.centerIn: parent
      spacing: Style.marginS

      NIcon {
        icon: root.running ? "devices" : "devices-off"
        pointSize: Style.fontSizeM
        color: root.running ? Color.mOnSurface : Color.mOnSurfaceVariant
      }

      Repeater {
        model: root.main?.devices ?? []

        StatusDot {
          required property var modelData
          online: modelData.online
        }
      }
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: root.pluginApi?.openPanel(root.screen, root)
    onEntered: {
      var off = (root.main?.offlineDevices ?? []).map(d => d.name);
      var text = !root.running ? "Tailscale is not connected" : off.length ? "Offline: " + off.join(", ") : "All devices online";
      TooltipService.show(root, text, BarService.getTooltipDirection(root.screen?.name));
    }
    onExited: TooltipService.hide()
  }
}
