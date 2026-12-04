import QtQuick
import QtQuick.Layouts
import McuStudio

Item {
    id: root
    // Open immediately into the live workspace by default; replayable anytime via Command Palette
    property bool active: false
    visible: active && !AppInfo.screenshotMode
    z: 9999

    property real progress: 0.0
    property int stageIndex: 0
    property real scanY: 0.0
    property real ringOuterAngle: 0
    property real ringInnerAngle: 0

    readonly property var stageLabels: [
        qsTr("CALIBRATING SWD TELEMETRY BUS"),
        qsTr("MOUNTING DWARF & RTOS KERNEL MAP"),
        qsTr("RHINE LAB TERMINAL // ONLINE")
    ]

    function skip() {
        bootSeq.stop()
        ringLoop.stop()
        active = false
    }

    function replay() {
        if (AppInfo.screenshotMode) return
        root.opacity = 1.0
        root.scale = 1.0
        heroWrap.opacity = 0.0
        heroWrap.scale = 0.86
        textCol.opacity = 0.0
        root.progress = 0.0
        root.stageIndex = 0
        root.scanY = 0.0
        root.active = true
        ringLoop.restart()
        bootSeq.restart()
    }

    Component.onCompleted: {
        if (!AppInfo.screenshotMode && root.active) {
            replay()
        } else {
            root.active = false
        }
    }

    // Swallow all pointer/hover events while boot screen is up; click skips
    HoverHandler {}
    TapHandler {
        onTapped: root.skip()
    }

    ParallelAnimation {
        id: ringLoop
        loops: Animation.Infinite
        NumberAnimation {
            target: root
            property: "ringOuterAngle"
            from: 0; to: 360; duration: 6000
        }
        NumberAnimation {
            target: root
            property: "ringInnerAngle"
            from: 360; to: 0; duration: 4200
        }
    }

    SequentialAnimation {
        id: bootSeq

        ParallelAnimation {
            NumberAnimation {
                target: heroWrap; property: "opacity"; from: 0.0; to: 1.0
                duration: 280; easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: heroWrap; property: "scale"; from: 0.86; to: 1.0
                duration: 360; easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: textCol; property: "opacity"; from: 0.0; to: 1.0
                duration: 320; easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root; property: "scanY"; from: 0.0; to: 1.0
                duration: 950; easing.type: Easing.InOutQuad
            }
            SequentialAnimation {
                ScriptAction { script: root.stageIndex = 0 }
                NumberAnimation {
                    target: root; property: "progress"; from: 0.0; to: 0.42
                    duration: 340; easing.type: Easing.OutCubic
                }
                ScriptAction { script: root.stageIndex = 1 }
                NumberAnimation {
                    target: root; property: "progress"; from: 0.42; to: 0.86
                    duration: 380; easing.type: Easing.OutCubic
                }
                ScriptAction { script: root.stageIndex = 2 }
                NumberAnimation {
                    target: root; property: "progress"; from: 0.86; to: 1.0
                    duration: 240; easing.type: Easing.OutCubic
                }
            }
        }

        PauseAnimation { duration: 180 }

        ParallelAnimation {
            NumberAnimation {
                target: root; property: "opacity"; from: 1.0; to: 0.0
                duration: 300; easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root; property: "scale"; from: 1.0; to: 1.025
                duration: 300; easing.type: Easing.OutCubic
            }
        }

        ScriptAction {
            script: {
                ringLoop.stop()
                root.active = false
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.bgCanvas
    }

    // Rhine coordinate blueprint grid + orbital sweep arcs
    Canvas {
        id: gridBg
        anchors.fill: parent
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        Component.onCompleted: requestPaint()

        onPaint: {
            if (width <= 0 || height <= 0) return
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            var step = 48
            ctx.strokeStyle = Theme.alpha(Theme.borderStrong, Theme.isDark ? 0.16 : 0.22).toString()
            ctx.lineWidth = 1

            for (var x = step; x < width; x += step) {
                ctx.beginPath()
                ctx.moveTo(x, 0)
                ctx.lineTo(x, height)
                ctx.stroke()
            }
            for (var y = step; y < height; y += step) {
                ctx.beginPath()
                ctx.moveTo(0, y)
                ctx.lineTo(width, y)
                ctx.stroke()
            }

            // Large subtle concentric orbital guide circles
            var cx = width / 2
            var cy = height / 2 - 24
            ctx.strokeStyle = Theme.alpha(Theme.accent, Theme.isDark ? 0.14 : 0.12).toString()
            ctx.lineWidth = 1.2
            ctx.beginPath()
            ctx.arc(cx, cy, 170, 0, Math.PI * 2)
            ctx.stroke()

            ctx.strokeStyle = Theme.alpha(Theme.hueCyan, Theme.isDark ? 0.14 : 0.12).toString()
            ctx.beginPath()
            ctx.arc(cx, cy, 240, 0, Math.PI * 2)
            ctx.stroke()
        }
    }

    // Horizontal coordinate scan beam
    Rectangle {
        visible: root.scanY > 0.01 && root.scanY < 0.99
        anchors.left: parent.left
        anchors.right: parent.right
        y: root.height * root.scanY
        height: 2
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 0.25; color: Theme.alpha(Theme.accent, 0.45) }
            GradientStop { position: 0.5; color: Theme.alpha(Theme.hueCyan, 0.70) }
            GradientStop { position: 0.75; color: Theme.alpha(Theme.accent, 0.45) }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }

    // Center telemetry emblem & terminal status
    ColumnLayout {
        anchors.centerIn: parent
        spacing: Theme.s6

        Item {
            id: heroWrap
            Layout.alignment: Qt.AlignHCenter
            implicitWidth: 164
            implicitHeight: 164
            opacity: 0.0
            scale: 0.86

            Canvas {
                id: outerRing
                anchors.fill: parent
                rotation: root.ringOuterAngle
                Component.onCompleted: requestPaint()
                onPaint: {
                    if (width <= 0 || height <= 0) return
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)
                    var cx = width / 2
                    var cy = height / 2
                    ctx.lineWidth = 1.5
                    ctx.strokeStyle = Theme.alpha(Theme.accent, 0.65).toString()
                    ctx.beginPath()
                    ctx.arc(cx, cy, 74, 0.15, Math.PI * 0.78)
                    ctx.stroke()
                    ctx.beginPath()
                    ctx.arc(cx, cy, 74, Math.PI + 0.15, Math.PI * 1.78)
                    ctx.stroke()

                    // Small orbital satellite dot
                    ctx.fillStyle = Theme.accent.toString()
                    ctx.beginPath()
                    ctx.arc(cx + Math.cos(0.15) * 74, cy + Math.sin(0.15) * 74, 3.2, 0, Math.PI * 2)
                    ctx.fill()
                }
            }

            Canvas {
                id: innerRing
                anchors.fill: parent
                rotation: root.ringInnerAngle
                Component.onCompleted: requestPaint()
                onPaint: {
                    if (width <= 0 || height <= 0) return
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)
                    var cx = width / 2
                    var cy = height / 2
                    ctx.lineWidth = 1.2
                    ctx.strokeStyle = Theme.alpha(Theme.hueCyan, 0.55).toString()
                    for (var i = 0; i < 12; ++i) {
                        var a = (i / 12) * Math.PI * 2
                        ctx.beginPath()
                        ctx.arc(cx, cy, 58, a, a + 0.24)
                        ctx.stroke()
                    }
                }
            }

            RhineLogoMark {
                anchors.centerIn: parent
                size: 86
                animated: false
            }
        }

        ColumnLayout {
            id: textCol
            Layout.alignment: Qt.AlignHCenter
            spacing: Theme.s2 + 2
            opacity: 0.0

            Text {
                Layout.alignment: Qt.AlignHCenter
                text: "RHINE LAB // EMBEDDED HARNESS TERMINAL"
                font.family: Theme.fontMono
                font.pixelSize: Theme.textSm
                font.weight: Theme.weightBold
                font.letterSpacing: 2.2
                color: Theme.accent
            }

            Text {
                Layout.alignment: Qt.AlignHCenter
                text: qsTr("MCU Harness Studio")
                font.family: Theme.fontSans
                font.pixelSize: Theme.text2xl
                font.weight: Theme.weightBold
                color: Theme.textPrimary
            }

            // Precision calibration progress track
            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                implicitWidth: 320
                implicitHeight: 4
                radius: 2
                color: Theme.bgElevated
                border.color: Theme.borderSubtle
                border.width: 1

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.max(4, parent.width * root.progress)
                    radius: 2
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: Theme.accent }
                        GradientStop { position: 1.0; color: Theme.hueCyan }
                    }
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.s3

                Text {
                    text: root.stageLabels[Math.max(0, Math.min(root.stageLabels.length - 1, root.stageIndex))]
                    font.family: Theme.fontMono
                    font.pixelSize: Theme.textXs
                    font.letterSpacing: 0.8
                    color: Theme.textSecondary
                }

                Text {
                    text: Math.round(root.progress * 100) + "%"
                    font.family: Theme.fontMono
                    font.pixelSize: Theme.textXs
                    font.weight: Theme.weightBold
                    color: Theme.hueCyan
                }
            }
        }
    }

    // Bottom corner serial stamp & skip hint
    RowLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Theme.s6

        Text {
            text: "RL-SYS // CORTEX-M TELEMETRY CORE v" + (AppInfo.version || "1.0.0")
            font.family: Theme.fontMono
            font.pixelSize: Theme.textXs
            color: Theme.textMuted
        }

        Item { Layout.fillWidth: true }

        Text {
            text: qsTr("Click anywhere or press Esc to skip")
            font.family: Theme.fontMono
            font.pixelSize: Theme.textXs
            color: Theme.textMuted
        }
    }
}
