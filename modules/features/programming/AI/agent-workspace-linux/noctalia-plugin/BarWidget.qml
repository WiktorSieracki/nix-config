import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Services.UI
import qs.Widgets

// Bar capsule shown only while an agent workspace runs: "agent working" with a
// pulsing dot while the agent acts, "agent idle" between actions, "agent
// paused" when you paused it. Left click opens the live preview panel.
Item {
  id: root

  property var pluginApi: null

  property ShellScreen screen
  property string widgetId: ""
  property string section: ""
  property int sectionWidgetIndex: -1
  property int sectionWidgetsCount: 0

  readonly property string screenName: screen ? screen.name : ""
  readonly property string barPosition: Settings.getBarPositionForScreen(screenName)
  readonly property bool isVertical: barPosition === "left" || barPosition === "right"
  readonly property real capsuleHeight: Style.getCapsuleHeightForScreen(screenName)
  readonly property real barFontSize: Style.getBarFontSizeForScreen(screenName)

  readonly property var main: pluginApi?.mainInstance ?? null
  readonly property var summary: main?.summary ?? ({
                                                     "visible": false
                                                   })
  readonly property bool shown: summary.visible === true
  readonly property bool working: summary.state === "working"
  readonly property bool halted: summary.state === "paused" || summary.state === "read-only"

  readonly property color stateColor: working ? Color.mPrimary : (halted ? Color.mError : Color.mOnSurfaceVariant)
  readonly property color contentColor: mouseArea.containsMouse ? Color.mOnHover : Color.mOnSurface

  readonly property real contentWidth: isVertical ? capsuleHeight : horizontalRow.implicitWidth + Style.marginM * 2

  visible: shown
  implicitWidth: shown ? contentWidth : 0
  implicitHeight: capsuleHeight

  Rectangle {
    x: Style.pixelAlignCenter(parent.width, width)
    y: Style.pixelAlignCenter(parent.height, height)
    width: root.contentWidth
    height: root.capsuleHeight
    radius: Style.radiusL
    color: mouseArea.containsMouse ? Color.mHover : Style.capsuleColor
    border.color: Style.capsuleBorderColor
    border.width: Style.capsuleBorderWidth

    Row {
      id: horizontalRow
      anchors.centerIn: parent
      spacing: Style.marginS
      visible: !root.isVertical

      // State dot; it breathes while the agent is acting.
      Rectangle {
        id: dot
        anchors.verticalCenter: parent.verticalCenter
        width: Math.round(root.barFontSize * 0.7)
        height: width
        radius: width / 2
        color: root.stateColor

        SequentialAnimation on opacity {
          running: root.working && root.shown
          loops: Animation.Infinite
          onRunningChanged: if (!running)
                              dot.opacity = 1
          NumberAnimation {
            to: 0.25
            duration: 600
            easing.type: Easing.InOutQuad
          }
          NumberAnimation {
            to: 1
            duration: 600
            easing.type: Easing.InOutQuad
          }
        }
      }

      NIcon {
        anchors.verticalCenter: parent.verticalCenter
        icon: root.halted ? "player-pause" : "robot"
        applyUiScale: false
        color: root.contentColor
      }

      NText {
        anchors.verticalCenter: parent.verticalCenter
        text: root.summary.label || ""
        color: root.contentColor
        pointSize: root.barFontSize
        applyUiScale: false
      }
    }

    NIcon {
      anchors.centerIn: parent
      visible: root.isVertical
      icon: "robot"
      applyUiScale: false
      color: root.stateColor
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    enabled: root.shown
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: root.pluginApi?.openPanel(root.screen, this)
    onEntered: TooltipService.show(root, root.summary.tooltip || "", BarService.getTooltipDirection(root.screen?.name))
    onExited: TooltipService.hide()
  }
}
