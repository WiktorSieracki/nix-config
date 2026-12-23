import QtQuick
import qs.Commons

// Filled = online, ring = offline: readable without telling colors apart.
Rectangle {
  property bool online: false

  implicitWidth: 8
  implicitHeight: implicitWidth
  radius: width / 2
  color: online ? Color.mPrimary : "transparent"
  border.width: online ? 0 : 1.5
  border.color: Color.mError
}
