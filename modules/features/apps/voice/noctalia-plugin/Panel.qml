import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Widgets

// What was said, newest at the bottom. Long entries are cut to three lines; a
// click shows all of one, another click folds it again. Below, a field to type
// instead of talking.
Item {
  id: root

  property var pluginApi: null
  readonly property var geometryPlaceholder: panelContainer
  property real contentPreferredWidth: 480 * Style.uiScaleRatio
  property real contentPreferredHeight: 600 * Style.uiScaleRatio
  readonly property bool allowAttach: true
  anchors.fill: parent

  readonly property var main: pluginApi?.mainInstance ?? null

  // Whether the newest entry is in view, so that a new one may scroll there.
  property bool following: true

  Component.onCompleted: {
    main?.foldAll();
    field.text = main?.draft ?? "";
    Qt.callLater(field.inputItem.forceActiveFocus);
  }

  function send() {
    if (!main?.write(field.text))
      return;
    field.text = "";
    following = true;
    Qt.callLater(list.positionViewAtEnd);
  }

  function when(seconds) {
    var date = new Date(seconds * 1000);
    var today = date.toDateString() === new Date().toDateString();
    return Qt.formatDateTime(date, today ? "HH:mm" : "d MMM HH:mm");
  }

  Rectangle {
    id: panelContainer

    anchors.fill: parent
    color: "transparent"

    ColumnLayout {
      anchors.fill: parent
      anchors.margins: Style.marginL
      spacing: Style.marginM

      RowLayout {
        spacing: Style.marginM

        NIcon {
          icon: root.main?.icon ?? "microphone-off"
          pointSize: Style.fontSizeXL
          color: root.main?.active ? Color.mPrimary : Color.mOnSurface
        }

        NText {
          text: "Hej Claude"
          pointSize: Style.fontSizeL
          font.weight: Style.fontWeightBold
          Layout.fillWidth: true
        }

        NText {
          text: root.main?.label ?? ""
          color: root.main?.active ? Color.mPrimary : Color.mOnSurfaceVariant
        }
      }

      NText {
        visible: list.count === 0
        text: "Nothing was said yet. Say “Hej Claude” or type below."
        color: Color.mOnSurfaceVariant
        wrapMode: Text.Wrap
        Layout.fillWidth: true
        Layout.fillHeight: true
        verticalAlignment: Text.AlignTop
      }

      NListView {
        id: list

        visible: count > 0
        Layout.fillWidth: true
        Layout.fillHeight: true
        spacing: Style.marginS
        gradientColor: Color.mSurface
        model: root.main?.entries ?? null
        // All of them, or the height is a guess and the end is missed.
        cacheBuffer: 100000

        onContentYChanged: if (moving)
                             root.following = contentY >= contentHeight - height - 20
        onContentHeightChanged: if (root.following)
                                  Qt.callLater(positionViewAtEnd)
        onHeightChanged: if (root.following)
                           Qt.callLater(positionViewAtEnd)

        delegate: Rectangle {
          id: entry

          required property int index
          required property string who
          required property string text
          required property int time
          required property bool open
          readonly property bool mine: who === "you"
          readonly property bool foldable: open || words.truncated

          width: list.availableWidth
          height: column.implicitHeight + Style.marginM * 2
          radius: Style.radiusM
          color: mouse.containsMouse && foldable ? Qt.alpha(Color.mHover, 0.25) : mine ? Color.mSurfaceVariant : Qt.alpha(Color.mPrimary, 0.12)

          ColumnLayout {
            id: column

            anchors {
              left: parent.left
              right: parent.right
              top: parent.top
              margins: Style.marginM
            }
            spacing: Style.marginXS

            RowLayout {
              spacing: Style.marginS

              NText {
                text: entry.mine ? "You" : "Claude"
                pointSize: Style.fontSizeS
                font.weight: Style.fontWeightBold
                color: entry.mine ? Color.mSecondary : Color.mPrimary
              }

              NText {
                text: root.when(entry.time)
                pointSize: Style.fontSizeXS
                color: Color.mOnSurfaceVariant
                Layout.fillWidth: true
              }

              NIcon {
                visible: entry.foldable
                icon: entry.open ? "chevron-up" : "chevron-down"
                pointSize: Style.fontSizeM
                color: Color.mOnSurfaceVariant
              }
            }

            NText {
              id: words

              text: entry.text
              wrapMode: Text.Wrap
              elide: Text.ElideRight
              maximumLineCount: entry.open ? 100000 : 3
              Layout.fillWidth: true
            }
          }

          MouseArea {
            id: mouse

            anchors.fill: parent
            enabled: entry.foldable
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              // The one that was clicked stays in view, not the end.
              root.following = false;
              root.main.fold(entry.index);
              Qt.callLater(list.positionViewAtIndex, entry.index, ListView.Contain);
            }
          }
        }
      }

      RowLayout {
        spacing: Style.marginS

        NTextInput {
          id: field

          Layout.fillWidth: true
          placeholderText: root.main?.running ? "Write to Claude" : "The voice service is not running"
          inputItem.maximumLength: 10000
          onTextChanged: if (root.main)
                           root.main.draft = text
          Keys.onReturnPressed: root.send()
          Keys.onEnterPressed: root.send()
        }

        NIconButton {
          icon: "send"
          tooltipText: "Send (Enter)"
          enabled: (root.main?.running ?? false) && field.text.trim() !== ""
          baseSize: Style.baseWidgetSize * 1.1
          customRadius: Style.iRadiusS
          onClicked: root.send()
        }
      }
    }
  }
}
