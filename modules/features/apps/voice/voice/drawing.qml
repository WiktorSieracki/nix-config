// Draws on top of one monitor, from the JSON in VOICE_DRAWING. Started by draw.py.
//
// The surface takes no keyboard and an empty input region, so the mouse and the
// focus stay with what lies below. Positions are shares of the monitor.
import QtQuick
import Quickshell
import Quickshell.Wayland

ShellRoot {
    id: root

    readonly property var drawing: JSON.parse(Quickshell.env("VOICE_DRAWING"))
    readonly property var target: Quickshell.screens.find(s => s.name === drawing.monitor)

    settings.watchFiles: false
    Component.onCompleted: {
        if (!target) {
            console.log("voice-drawing: no monitor");
            Qt.exit(1);
        }
    }

    PanelWindow {
        id: panel

        screen: root.target ?? null
        visible: !!root.target
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        mask: Region {}
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        WlrLayershell.namespace: "voice-drawing"
        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        Canvas {
            id: canvas

            property bool said: false

            anchors.fill: parent
            onPainted: {
                if (said || width < 2)
                    return;
                said = true;
                end.start();
                console.log("voice-drawing: shown");
            }

            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                ctx.lineCap = ctx.lineJoin = "round";
                for (const shape of root.drawing.shapes)
                    draw(ctx, shape);
            }

            // Twice: a dark edge keeps every colour readable on every background.
            function stroke(ctx, colour, path) {
                for (const [width, style] of [[8, "rgba(0, 0, 0, 0.55)"], [4, colour]]) {
                    ctx.beginPath();
                    path();
                    ctx.lineWidth = width;
                    ctx.strokeStyle = style;
                    ctx.stroke();
                }
            }

            function draw(ctx, shape) {
                const p = shape.points.map(([x, y]) => [x * width, y * height]);
                const [ax, ay] = p[0], [bx, by] = p[p.length - 1];
                const left = Math.min(ax, bx), top = Math.min(ay, by), w = Math.abs(bx - ax), h = Math.abs(by - ay);
                switch (shape.kind) {
                case "box":
                    stroke(ctx, shape.colour, () => ctx.roundedRect(left, top, w, h, 6, 6));
                    break;
                case "circle":
                    stroke(ctx, shape.colour, () => ctx.ellipse(left, top, w, h));
                    break;
                case "arrow":
                    const angle = Math.atan2(by - ay, bx - ax), head = Math.min(22, Math.hypot(w, h) / 2);
                    stroke(ctx, shape.colour, () => {
                        ctx.moveTo(ax, ay);
                        ctx.lineTo(bx, by);
                        for (const side of [-0.5, 0.5]) {
                            ctx.moveTo(bx, by);
                            ctx.lineTo(bx - head * Math.cos(angle + side), by - head * Math.sin(angle + side));
                        }
                    });
                    break;
                case "line":
                    stroke(ctx, shape.colour, () => {
                        ctx.moveTo(ax, ay);
                        // Through the middles, so that a freehand line has no corners.
                        for (let i = 1; i < p.length - 1; i++)
                            ctx.quadraticCurveTo(p[i][0], p[i][1], (p[i][0] + p[i + 1][0]) / 2, (p[i][1] + p[i + 1][1]) / 2);
                        ctx.lineTo(bx, by);
                    });
                    break;
                }
            }
        }

        Repeater {
            model: root.drawing.shapes.filter(s => s.text)

            Rectangle {
                id: note

                required property var modelData
                readonly property var xs: modelData.points.map(p => p[0] * panel.width)
                readonly property var ys: modelData.points.map(p => p[1] * panel.height)
                readonly property bool alone: modelData.kind === "label"
                readonly property bool arrow: modelData.kind === "arrow"
                readonly property real below: Math.max(...ys) + 10
                readonly property real above: Math.min(...ys) - 10 - height
                // An arrow carries its text at the tail, a label starts at its
                // place, and the rest have it above or, at the top edge, below.
                readonly property real wantedX: alone ? xs[0] : arrow ? xs[0] - width / 2 : Math.min(...xs)
                readonly property real wantedY: alone ? ys[0] : arrow ? (ys[1] < ys[0] ? ys[0] + 10 : ys[0] - 10 - height) : above >= 0 ? above : below

                x: Math.max(4, Math.min(wantedX, panel.width - width - 4))
                y: Math.max(4, Math.min(wantedY, panel.height - height - 4))
                width: words.width + 20
                height: words.height + 10
                radius: 6
                color: "#d9101014"
                border.color: modelData.colour
                border.width: 2

                Text {
                    id: words

                    anchors.centerIn: parent
                    width: Math.min(implicitWidth, 420)
                    text: note.modelData.text
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: "white"
                    font.pixelSize: 18
                }
            }
        }
    }

    Timer {
        id: end

        interval: root.drawing.seconds * 1000
        onTriggered: Qt.quit()
    }
}
