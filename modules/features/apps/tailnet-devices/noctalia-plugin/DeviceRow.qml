import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Widgets
import "devices.js" as Devices

Rectangle {
  id: root

  required property var modelData
  property bool wakeAvailable: false
  property bool waking: false

  property bool sleepPending: false
  property bool shuttingDown: false
  // First click arms the shutdown, the second one confirms it.
  property bool shutDownArmed: false
  property var battery: null

  signal wakeRequested
  signal sleepRequested
  signal shutDownRequested
  signal menuRequested(real x, real y)

  Layout.fillWidth: true
  implicitHeight: 58 * Style.uiScaleRatio
  radius: Style.radiusM
  color: modelData.online ? Color.mSurfaceVariant : "transparent"
  border.width: modelData.online && !mouse.containsMouse ? 0 : 1
  border.color: mouse.containsMouse ? Color.mPrimary : Color.mOutline

  // Declared before the content, so the Wake button stays on top of it.
  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    cursorShape: Qt.PointingHandCursor
    onClicked: event => root.menuRequested(event.x, event.y)
  }

  RowLayout {
    anchors.fill: parent
    anchors.leftMargin: Style.marginL
    anchors.rightMargin: Style.marginL
    spacing: Style.marginL

    NIcon {
      Layout.preferredWidth: 28 * Style.uiScaleRatio
      horizontalAlignment: Text.AlignHCenter
      icon: root.modelData.icon
      pointSize: Style.fontSizeXXL
      color: root.modelData.online ? Color.mPrimary : Color.mOnSurfaceVariant
      opacity: root.modelData.online ? 1 : 0.5
    }

    ColumnLayout {
      Layout.fillWidth: true
      spacing: 0

      NText {
        Layout.fillWidth: true
        text: root.modelData.name
        font.weight: Style.fontWeightBold
        elide: Text.ElideRight
        opacity: root.modelData.online ? 1 : 0.75
      }

      NText {
        Layout.fillWidth: true
        text: root.modelData.detail
        pointSize: Style.fontSizeS
        color: Color.mOnSurfaceVariant
        elide: Text.ElideRight
        opacity: 0.8
      }
    }

    NButton {
      visible: root.modelData.canWake && root.wakeAvailable
      enabled: !root.waking
      text: root.waking ? "Waking…" : "Wake"
      icon: "power"
      fontSize: Style.fontSizeS
      onClicked: root.wakeRequested()
    }

    // One click, unlike the shutdown: nothing is lost and Wake undoes it.
    NIconButton {
      visible: root.modelData.canSleep && root.wakeAvailable && !root.shuttingDown
      enabled: !root.sleepPending
      icon: "moon"
      baseSize: Style.baseWidgetSize * 0.8
      tooltipText: "Sleep"
      onClicked: root.sleepRequested()
    }

    // Only where the desktop can also be woken again.
    NButton {
      visible: root.modelData.canPowerOff && root.wakeAvailable
      enabled: !root.shuttingDown
      text: root.shuttingDown ? "Shutting down…" : root.shutDownArmed ? "Confirm" : "Shut down"
      icon: "power"
      fontSize: Style.fontSizeS
      outlined: !root.shutDownArmed
      backgroundColor: Color.mError
      textColor: Color.mOnError
      onClicked: root.shutDownRequested()
    }

    RowLayout {
      visible: root.battery !== null
      spacing: Style.marginXS

      NIcon {
        icon: root.battery ? Devices.batteryIcon(root.battery) : ""
        pointSize: Style.fontSizeL
        color: root.battery?.low ? Color.mError : Color.mOnSurfaceVariant
      }

      NText {
        text: (root.battery?.level ?? 0) + "%"
        pointSize: Style.fontSizeS
        color: root.battery?.low ? Color.mError : Color.mOnSurfaceVariant
      }
    }

    StatusDot {
      implicitWidth: 10
      online: root.modelData.online
      asleep: root.modelData.asleep
    }
  }
}
