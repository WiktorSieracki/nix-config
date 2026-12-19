import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Services.UI
import qs.Widgets

// The dropdown: a live preview of each running agent workspace, what the agent
// did last, and pause / stop. Loaded on open and destroyed on close, so frames
// are only captured while you are looking.
Item {
  id: root

  property var pluginApi: null
  readonly property var geometryPlaceholder: panelContainer
  property real contentPreferredWidth: 720 * Style.uiScaleRatio
  property real contentPreferredHeight: 560 * Style.uiScaleRatio
  readonly property bool allowAttach: true
  anchors.fill: parent

  readonly property var main: pluginApi?.mainInstance ?? null
  readonly property var rows: main?.summary?.rows ?? []
  readonly property bool paused: main?.paused ?? false

  // About one frame a second while the panel is open.
  Timer {
    interval: 1000
    running: root.main !== null
    repeat: true
    triggeredOnStart: true
    onTriggered: root.main.captureFrames()
  }

  function closeSelf() {
    root.pluginApi?.withCurrentScreen(screen => root.pluginApi.closePanel(screen));
  }

  Rectangle {
    id: panelContainer
    anchors.fill: parent
    color: "transparent"

    ColumnLayout {
      anchors {
        fill: parent
        margins: Style.marginM
      }
      spacing: Style.marginL

      Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        color: Color.mSurfaceVariant
        radius: Style.radiusL

        ColumnLayout {
          anchors.fill: parent
          anchors.margins: Style.marginM
          spacing: Style.marginM

          // ── header ─────────────────────────────────────────────────────
          RowLayout {
            spacing: Style.marginM

            NIcon {
              icon: "robot"
              pointSize: Style.fontSizeXL
            }

            NText {
              text: "Agent workspace"
              pointSize: Style.fontSizeL
              font.weight: Font.Medium
              color: Color.mOnSurface
            }

            Item {
              Layout.fillWidth: true
            }

            NButton {
              text: root.paused ? "Resume" : "Pause"
              icon: root.paused ? "player-play" : "player-pause"
              fontSize: Style.fontSizeS
              outlined: !root.paused
              onClicked: root.main?.togglePause()
            }
          }

          NText {
            visible: root.rows.length === 0
            text: "No agent workspace is running."
            color: Color.mOnSurfaceVariant
          }

          // ── one card per workspace ─────────────────────────────────────
          Repeater {
            model: root.rows

            delegate: ColumnLayout {
              Layout.fillWidth: true
              Layout.fillHeight: true
              spacing: Style.marginS

              RowLayout {
                spacing: Style.marginS

                NText {
                  text: modelData.purpose || modelData.id
                  font.weight: Font.Medium
                  color: Color.mOnSurface
                  elide: Text.ElideRight
                  Layout.fillWidth: true
                }

                NText {
                  text: modelData.state + (modelData.action ? " · " + modelData.action + " " + modelData.actionAge : "") + (modelData.uptime ? " · up " + modelData.uptime : "")
                  pointSize: Style.fontSizeXS
                  color: modelData.state === "working" ? Color.mPrimary : Color.mOnSurfaceVariant
                }
              }

              Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: 180 * Style.uiScaleRatio
                color: Color.mSurface
                radius: Style.radiusM
                clip: true

                Image {
                  anchors.fill: parent
                  anchors.margins: Style.marginXS
                  fillMode: Image.PreserveAspectFit
                  asynchronous: true
                  cache: false
                  smooth: true
                  readonly property string path: root.main?.frames?.[modelData.id] ?? ""
                  // The version query makes Image reload the same file.
                  source: path ? "file://" + path + "?v=" + (root.main?.frameVersion ?? 0) : ""
                }

                NText {
                  anchors.centerIn: parent
                  visible: !(root.main?.frames?.[modelData.id])
                  text: "Loading preview…"
                  color: Color.mOnSurfaceVariant
                }
              }

              RowLayout {
                spacing: Style.marginS

                Item {
                  Layout.fillWidth: true
                }

                NButton {
                  text: "Open viewer"
                  icon: "external-link"
                  fontSize: Style.fontSizeS
                  outlined: true
                  onClicked: {
                    root.main?.openViewer(modelData.id);
                    root.closeSelf();
                  }
                }

                NButton {
                  text: "Stop"
                  icon: "player-stop"
                  fontSize: Style.fontSizeS
                  backgroundColor: Color.mError
                  textColor: Color.mOnError
                  onClicked: root.main?.stop(modelData.id)
                }
              }
            }
          }
        }
      }
    }
  }
}
