import QtQuick
import QtQuick.Layouts
import McuStudio

Item {
    id: root
    property bool probeConnected: false
    property string probeBackend: "jlink"
    property bool probeHalted: false
    property string deviceName: "STM32"
    property bool elfExists: false
    property bool svdExists: false
    property bool iocExists: false
    property bool compact: false

    property real pulsePhase: 0.0

    NumberAnimation on pulsePhase {
        from: 0.0
        to: 1.0
        duration: 1800
        loops: Animation.Infinite
        running: root.probeConnected && root.visible && Theme.animationsEnabled
        onRunningChanged: linkCanvas.requestPaint()
    }

    onPulsePhaseChanged: linkCanvas.requestPaint()
    onProbeConnectedChanged: linkCanvas.requestPaint()
    onProbeHaltedChanged: linkCanvas.requestPaint()
    onElfExistsChanged: linkCanvas.requestPaint()
    onSvdExistsChanged: linkCanvas.requestPaint()
    onIocExistsChanged: linkCanvas.requestPaint()

    Connections {
        target: Theme
        function onIsDarkChanged() { linkCanvas.requestPaint() }
    }

    implicitWidth: 420
    implicitHeight: nodesRow.implicitHeight

    readonly property color probeLinkColor: {
        if (!probeConnected) return Theme.textMuted
        return probeHalted ? Theme.hueAmber : Theme.hueEmerald
    }
    readonly property color symLinkColor: {
        if (elfExists && svdExists) return Theme.hueCyan
        if (elfExists || svdExists || iocExists) return Theme.hueAmber
        return Theme.textMuted
    }

    // Signal link lines behind the 4 nodes
    Canvas {
        id: linkCanvas
        anchors.fill: parent
        Component.onCompleted: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
            if (width <= 0 || height <= 0) return
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            var y = height * 0.44
            var xs = [width * 0.125, width * 0.375, width * 0.625, width * 0.875]

            // Segment 0->1 and 1->2 depend on probeConnected; 2->3 depends on symbol availability
            var segColors = [
                root.probeLinkColor.toString(),
                root.probeLinkColor.toString(),
                root.symLinkColor.toString()
            ]
            var segActive = [
                root.probeConnected,
                root.probeConnected,
                root.elfExists || root.svdExists || root.iocExists
            ]

            for (var i = 0; i < 3; ++i) {
                var x0 = xs[i] + 18
                var x1 = xs[i + 1] - 18
                if (x1 <= x0) continue

                ctx.strokeStyle = segColors[i]
                ctx.lineWidth = segActive[i] ? 2.0 : 1.2
                ctx.beginPath()
                if (segActive[i]) {
                    ctx.moveTo(x0, y)
                    ctx.lineTo(x1, y)
                } else {
                    for (var dx = x0; dx < x1; dx += 7) {
                        ctx.moveTo(dx, y)
                        ctx.lineTo(Math.min(x1, dx + 3.5), y)
                    }
                }
                ctx.stroke()

                // Arrowhead chevron at destination
                ctx.beginPath()
                ctx.moveTo(x1 - 5, y - 3.5)
                ctx.lineTo(x1, y)
                ctx.lineTo(x1 - 5, y + 3.5)
                ctx.stroke()

                // Live telemetry pulse packet traveling along active SWD links
                if (root.probeConnected && i < 2 && Theme.animationsEnabled) {
                    var px = x0 + (x1 - x0) * ((root.pulsePhase + i * 0.35) % 1.0)
                    ctx.fillStyle = segColors[i]
                    ctx.beginPath()
                    ctx.arc(px, y, 3.0, 0, Math.PI * 2)
                    ctx.fill()
                }
            }
        }
    }

    RowLayout {
        id: nodesRow
        anchors.fill: parent
        spacing: 0

        // Node 1: STUDIO
        ColumnLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            spacing: 4

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                width: root.compact ? 32 : 36
                height: width
                radius: Theme.radiusLg
                color: Theme.bgElevated
                border.color: Theme.accent
                border.width: 1

                Icon {
                    anchors.centerIn: parent
                    name: Icons.terminal
                    size: root.compact ? 14 : 16
                    color: Theme.accent
                }
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: "STUDIO"
                font.family: Theme.fontMono
                font.pixelSize: 10
                font.weight: Theme.weightBold
                color: Theme.textPrimary
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: "RPC"
                font.family: Theme.fontMono
                font.pixelSize: 9
                color: Theme.textMuted
            }
        }

        // Node 2: SWD PROBE
        ColumnLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            spacing: 4

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                width: root.compact ? 32 : 36
                height: width
                radius: Theme.radiusLg
                color: root.probeConnected ? Theme.alpha(root.probeLinkColor, 0.14) : Theme.bgElevated
                border.color: root.probeLinkColor
                border.width: 1

                Icon {
                    anchors.centerIn: parent
                    name: root.probeConnected ? Icons.plugZap : Icons.unplug
                    size: root.compact ? 14 : 16
                    color: root.probeLinkColor
                }
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: (root.probeBackend || "SWD").toUpperCase()
                font.family: Theme.fontMono
                font.pixelSize: 10
                font.weight: Theme.weightBold
                color: Theme.textPrimary
                elide: Text.ElideRight
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: root.probeConnected ? (root.probeHalted ? qsTr("Halted") : qsTr("Active")) : qsTr("Offline")
                font.family: Theme.fontMono
                font.pixelSize: 9
                color: root.probeLinkColor
                elide: Text.ElideRight
            }
        }

        // Node 3: TARGET MCU
        ColumnLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            spacing: 4

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                width: root.compact ? 32 : 36
                height: width
                radius: Theme.radiusLg
                color: root.probeConnected ? Theme.alpha(root.probeLinkColor, 0.14) : Theme.bgElevated
                border.color: root.probeConnected ? root.probeLinkColor : Theme.borderStrong
                border.width: 1

                Icon {
                    anchors.centerIn: parent
                    name: Icons.cpu
                    size: root.compact ? 14 : 16
                    color: root.probeConnected ? root.probeLinkColor : Theme.textSecondary
                }
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: root.deviceName.length > 0 ? root.deviceName : "MCU"
                font.family: Theme.fontMono
                font.pixelSize: root.compact ? 9 : 10
                font.weight: Theme.weightBold
                color: Theme.textPrimary
                elide: Text.ElideRight
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: "SWD"
                font.family: Theme.fontMono
                font.pixelSize: 9
                color: Theme.textMuted
            }
        }

        // Node 4: SYMBOLS
        ColumnLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            spacing: 4

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                width: root.compact ? 32 : 36
                height: width
                radius: Theme.radiusLg
                color: root.elfExists ? Theme.alpha(Theme.hueCyan, 0.14) : Theme.bgElevated
                border.color: root.symLinkColor
                border.width: 1

                Icon {
                    anchors.centerIn: parent
                    name: Icons.fileCode
                    size: root.compact ? 14 : 16
                    color: root.symLinkColor
                }
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: "SYMBOLS"
                font.family: Theme.fontMono
                font.pixelSize: 10
                font.weight: Theme.weightBold
                color: Theme.textPrimary
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: (root.elfExists ? "ELF" : "-") + " " + (root.svdExists ? "SVD" : "-")
                font.family: Theme.fontMono
                font.pixelSize: 9
                color: root.symLinkColor
                elide: Text.ElideRight
            }
        }
    }
}
