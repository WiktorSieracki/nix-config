import QtQuick

// A plain word that acts as a button: dim at rest, bright when hovered,
// focused or selected.
Text {
    id: root

    property bool selected: false
    property color restColor
    property color activeColor
    signal clicked

    color: selected || activeFocus || area.containsMouse ? activeColor : restColor
    style: Text.Raised
    styleColor: "#80021416"
    activeFocusOnTab: true

    Accessible.role: Accessible.Button
    Accessible.name: text

    Behavior on color {
        ColorAnimation {
            duration: 150
        }
    }

    Keys.onReturnPressed: clicked()
    Keys.onEnterPressed: clicked()
    Keys.onSpacePressed: clicked()

    MouseArea {
        id: area
        anchors.fill: parent
        anchors.margins: -root.font.pixelSize * 0.5
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
