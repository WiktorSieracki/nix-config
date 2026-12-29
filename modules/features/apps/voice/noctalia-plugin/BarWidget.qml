import QtQuick
import Quickshell
import qs.Commons
import qs.Services.UI
import qs.Widgets

// The assistant's state, and left of it an eraser while it has a drawing on the
// screen. At rest only an icon; while a conversation goes on also a word.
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
  readonly property string look: main?.look ?? "gone"
  readonly property bool active: main?.active ?? false

  implicitWidth: isVertical ? capsuleHeight : capsules.implicitWidth
  implicitHeight: isVertical ? capsules.implicitHeight : capsuleHeight

  component Capsule: Rectangle {
    id: capsule

    property string icon
    property color iconColor: Color.mOnSurface
    property string label: ""
    property string tooltip
    property bool breathes: false
    readonly property color contentColor: area.containsMouse ? Color.mOnHover : iconColor

    signal clicked(var from)

    width: label ? content.implicitWidth + Style.marginM * 2 : root.capsuleHeight
    height: root.capsuleHeight
    radius: Style.radiusL
    color: area.containsMouse ? Color.mHover : Style.capsuleColor
    border.color: Style.capsuleBorderColor
    border.width: Style.capsuleBorderWidth

    Row {
      id: content

      anchors.centerIn: parent
      spacing: Style.marginS

      NIcon {
        id: glyph

        anchors.verticalCenter: parent.verticalCenter
        icon: capsule.icon
        applyUiScale: false
        color: capsule.contentColor

        SequentialAnimation on opacity {
          running: capsule.breathes && capsule.visible
          loops: Animation.Infinite
          onRunningChanged: if (!running)
                              glyph.opacity = 1
          NumberAnimation {
            to: 0.35
            duration: 700
            easing.type: Easing.InOutQuad
          }
          NumberAnimation {
            to: 1
            duration: 700
            easing.type: Easing.InOutQuad
          }
        }
      }

      NText {
        anchors.verticalCenter: parent.verticalCenter
        visible: capsule.label !== ""
        text: capsule.label
        color: capsule.contentColor
        pointSize: root.barFontSize
        applyUiScale: false
      }
    }

    MouseArea {
      id: area

      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: {
        TooltipService.hide();
        capsule.clicked(area);
      }
      onEntered: TooltipService.show(capsule, capsule.tooltip, BarService.getTooltipDirection(root.screen?.name))
      onExited: TooltipService.hide()
      onVisibleChanged: if (!visible && containsMouse)
                          TooltipService.hide()
    }
  }

  Grid {
    id: capsules

    anchors.centerIn: parent
    // A second column would leave a gap also when it is empty.
    columns: eraser.visible && !root.isVertical ? 2 : 1
    spacing: Style.marginS

    Capsule {
      id: eraser

      visible: (root.main?.drawings ?? 0) > 0
      icon: "eraser"
      tooltip: "Erase the drawings on the screen"
      onClicked: root.main?.erase()
    }

    Capsule {
      icon: root.main?.icon ?? "microphone-off"
      label: root.active && !root.isVertical ? root.main.label : ""
      iconColor: root.active ? Color.mPrimary : root.look === "waiting" ? Color.mOnSurface : Color.mOnSurfaceVariant
      breathes: root.look === "thinking"
      tooltip: "Hej Claude: " + (root.main?.label ?? "Not running")
      onClicked: from => root.pluginApi?.togglePanel(root.screen, from)
    }
  }
}
