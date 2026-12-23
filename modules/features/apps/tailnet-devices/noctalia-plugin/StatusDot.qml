import QtQuick
import qs.Commons
import qs.Widgets

// Filled = online, ring = offline, moon = asleep: readable without telling colors apart.
Rectangle {
  property bool online: false
  property bool asleep: false

  implicitWidth: 8
  implicitHeight: implicitWidth
  radius: width / 2
  color: online ? Color.mPrimary : "transparent"
  border.width: online || asleep ? 0 : 1.5
  border.color: Color.mError

  // Larger than the dot, whose size it leaves alone so the dots stay aligned.
  NIcon {
    anchors.centerIn: parent
    visible: parent.asleep
    icon: "moon-filled"
    pointSize: parent.width * 1.1
    applyUiScale: false
    color: Color.mTertiary
  }
}
