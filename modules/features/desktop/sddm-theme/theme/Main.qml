import QtQuick

Rectangle {
    id: root

    // Colours sampled from the wallpaper.
    readonly property color cream: "#f6e8bf" // the sunlit aqueduct
    readonly property color dimCream: "#b9c4a0" // the same light, in the shade
    readonly property color moss: "#c8dc6c" // the edges of the steps
    readonly property color clay: "#f59a6c" // the pine trunks

    // Designed at 1080p; everything scales with the screen height.
    readonly property real u: height / 1080
    readonly property real margin: 72 * u

    property int userIndex: Math.max(0, userModel.lastIndex)
    property int sessionIndex: Math.max(0, sessionModel.lastIndex)
    property string userName: ""
    property bool busy: false
    property string message: ""

    // Set by the feature on a machine with a fingerprint reader.
    readonly property bool fingerprint: config.fingerprint === "true"
    // What the reader says while it waits for a finger.
    property string readerHint: ""
    property bool readerRetry: false
    // While the `fingerprint` feature's listener runs, a touch is enough.
    property bool listening: false
    property string readerState: ""

    width: 1920
    height: 1080
    color: "#04211f"

    function selectUser(index) {
        if (busy || index < 0 || index >= users.count)
            return;
        userIndex = index;
        password.text = "";
        message = "";
        password.forceActiveFocus();
    }

    function submit() {
        if (busy)
            return;
        if (listening && password.text === "") {
            message = "Touch the fingerprint reader";
            return;
        }
        login(userName);
    }

    function login(name) {
        busy = true;
        message = "";
        readerHint = "";
        readerRetry = false;
        sddm.login(name, password.text, sessionIndex);
    }

    // "<time> listening | refused | match <account> | off", see listen.py.
    function readerChanged(state) {
        if (state === readerState)
            return;
        const first = readerState === "";
        readerState = state;
        const [, status, name] = state.trim().split(" ");
        listening = status !== "off";
        if (busy)
            return;
        if (status === "match") {
            password.text = "";
            login(name);
        } else if (status === "refused" && !first) {
            message = "Fingerprint not recognised, touch again";
            shake.restart();
        }
    }

    Timer {
        interval: 250
        running: root.fingerprint && primaryScreen
        repeat: true
        onTriggered: {
            const request = new XMLHttpRequest();
            request.onreadystatechange = () => {
                if (request.readyState === XMLHttpRequest.DONE && request.responseText)
                    root.readerChanged(request.responseText);
            };
            request.open("GET", "file:///run/fingerprint-login/state");
            request.send();
        }
    }

    Connections {
        target: sddm

        function onInformationMessage(text) {
            if (!root.busy || !/finger|swipe|timed out/i.test(text))
                return;
            const refused = /failed|too short|centered|remove|timed out/i.test(text);
            root.readerRetry = refused;
            // The reader asks again right after a refusal; keep the refusal up.
            if (refused)
                root.readerHint = "Not recognised, touch the reader again";
            else if (!root.readerHint)
                root.readerHint = "Touch the fingerprint reader";
        }

        function onLoginFailed() {
            // SDDM also reports a refused touch this way, while the reader is
            // still waiting for the next one.
            if (root.readerRetry) {
                root.readerRetry = false;
                shake.restart();
                return;
            }
            root.busy = false;
            password.text = "";
            root.message = root.readerHint ? "Fingerprint not recognised" : "Wrong password";
            password.forceActiveFocus();
            shake.restart();
        }
    }

    // Two optical sizes of one typeface: hairlines for the clock, sturdier
    // strokes for the small text.
    FontLoader {
        id: clockFace
        source: "fonts/clock.otf"
    }

    FontLoader {
        id: textFace
        source: "fonts/text.otf"
    }

    Image {
        anchors.fill: parent
        source: config.background
        sourceSize.height: root.height
        fillMode: Image.PreserveAspectCrop
        verticalAlignment: Image.AlignBottom
    }

    // Deepens the shade on the lowest steps so the text stays readable; the
    // rest of the painting is left untouched.
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: parent.height * 0.42
        gradient: Gradient {
            GradientStop {
                position: 0
                color: "#00031c1d"
            }
            GradientStop {
                position: 0.55
                color: "#b0031c1d"
            }
            GradientStop {
                position: 1
                color: "#e6031c1d"
            }
        }
    }

    // SDDM shows the theme on every monitor; only the primary one gets the form.
    Item {
        anchors.fill: parent
        visible: primaryScreen

        // Clock ----------------------------------------------------------------
        Column {
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.leftMargin: root.margin
            anchors.bottomMargin: root.margin - 6 * root.u

            Text {
                id: time
                color: root.cream
                font.family: clockFace.font.family
                font.weight: clockFace.font.weight
                font.pixelSize: 116 * root.u
                lineHeight: 0.95
            }

            Text {
                id: date
                color: root.dimCream
                font.family: textFace.font.family
                font.pixelSize: 24 * root.u
            }

            Timer {
                interval: 1000
                running: true
                repeat: true
                triggeredOnStart: true
                onTriggered: {
                    const now = new Date();
                    time.text = Qt.formatTime(now, "HH:mm");
                    date.text = now.toLocaleDateString(Qt.locale("en_GB"), "dddd, d MMMM");
                }
            }
        }

        // Login ----------------------------------------------------------------
        Column {
            id: form
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: root.margin - 6 * root.u
            width: 400 * root.u
            spacing: 18 * root.u

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 36 * root.u

                Repeater {
                    id: users
                    model: userModel

                    TextButton {
                        id: user
                        required property int index
                        required property string name
                        required property string realName

                        text: realName || name
                        selected: index === root.userIndex
                        restColor: root.dimCream
                        activeColor: root.cream
                        opacity: selected || activeFocus ? 1 : 0.85
                        font.family: textFace.font.family
                        font.pixelSize: 32 * root.u
                        // Tab goes password -> power; accounts have Up/Down.
                        activeFocusOnTab: false
                        onClicked: root.selectUser(index)

                        Binding {
                            target: root
                            property: "userName"
                            value: user.name
                            when: user.selected
                        }
                    }
                }
            }

            Item {
                id: field
                width: parent.width
                height: 52 * root.u

                transform: Translate {
                    id: offset
                }

                SequentialAnimation {
                    id: shake
                    loops: 2
                    NumberAnimation {
                        target: offset
                        property: "x"
                        to: 9 * root.u
                        duration: 50
                    }
                    NumberAnimation {
                        target: offset
                        property: "x"
                        to: -9 * root.u
                        duration: 80
                    }
                    NumberAnimation {
                        target: offset
                        property: "x"
                        to: 0
                        duration: 50
                    }
                }

                TextInput {
                    id: password
                    anchors.fill: parent
                    focus: true
                    clip: true
                    enabled: !root.busy
                    opacity: root.busy ? 0.5 : 1
                    echoMode: TextInput.Password
                    passwordCharacter: "•"
                    horizontalAlignment: TextInput.AlignHCenter
                    verticalAlignment: TextInput.AlignVCenter
                    color: root.cream
                    selectionColor: root.moss
                    selectedTextColor: root.color
                    font.pixelSize: 28 * root.u
                    font.letterSpacing: 5 * root.u
                    Accessible.name: "Password"

                    // No caret while empty: it would cut through the placeholder,
                    // and the bright underline already shows the focus.
                    cursorDelegate: Rectangle {
                        width: Math.max(2, 2 * root.u)
                        color: root.moss
                        visible: password.activeFocus && password.text !== ""
                    }

                    onTextEdited: root.message = ""
                    onAccepted: root.submit()
                    Keys.onUpPressed: root.selectUser(root.userIndex - 1)
                    Keys.onDownPressed: root.selectUser(root.userIndex + 1)
                    Keys.onEscapePressed: text = ""
                }

                Text {
                    anchors.centerIn: parent
                    visible: password.text === "" && !root.busy
                    text: root.listening ? "Password or fingerprint" : root.fingerprint ? "Password, or Enter for fingerprint" : "Password"
                    color: root.dimCream
                    opacity: 0.7
                    font.family: textFace.font.family
                    font.pixelSize: 22 * root.u
                }

                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: Math.max(2, 2 * root.u)
                    radius: height / 2
                    color: root.message ? root.clay : root.moss
                    opacity: password.activeFocus || root.message ? 1 : 0.5
                }
            }

            // Always laid out, so a message never moves the field.
            Text {
                width: parent.width
                height: 24 * root.u
                horizontalAlignment: Text.AlignHCenter
                text: root.busy ? root.readerHint || "Signing in…" : root.message || (keyboard.capsLock ? "Caps Lock is on" : "")
                color: root.message ? root.clay : root.dimCream
                font.family: textFace.font.family
                font.pixelSize: 19 * root.u
            }
        }

        // Session and power ----------------------------------------------------
        Column {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: root.margin
            anchors.bottomMargin: root.margin - 6 * root.u
            spacing: 18 * root.u

            // One session (niri) is the normal case, and then there is nothing
            // to choose.
            Row {
                anchors.right: parent.right
                visible: sessions.count > 1
                spacing: 28 * root.u

                Repeater {
                    id: sessions
                    model: sessionModel

                    TextButton {
                        required property int index
                        required property string name

                        text: name
                        selected: index === root.sessionIndex
                        restColor: root.dimCream
                        activeColor: root.moss
                        font.family: textFace.font.family
                        font.pixelSize: 20 * root.u
                        onClicked: root.sessionIndex = index
                    }
                }
            }

            Row {
                anchors.right: parent.right
                spacing: 32 * root.u

                TextButton {
                    text: "Sleep"
                    visible: sddm.canSuspend
                    restColor: root.dimCream
                    activeColor: root.cream
                    font.family: textFace.font.family
                    font.pixelSize: 22 * root.u
                    onClicked: sddm.suspend()
                }

                TextButton {
                    text: "Restart"
                    visible: sddm.canReboot
                    restColor: root.dimCream
                    activeColor: root.cream
                    font.family: textFace.font.family
                    font.pixelSize: 22 * root.u
                    onClicked: sddm.reboot()
                }

                TextButton {
                    text: "Shut down"
                    visible: sddm.canPowerOff
                    restColor: root.dimCream
                    activeColor: root.cream
                    font.family: textFace.font.family
                    font.pixelSize: 22 * root.u
                    onClicked: sddm.powerOff()
                }
            }
        }
    }

    Component.onCompleted: password.forceActiveFocus()
}
