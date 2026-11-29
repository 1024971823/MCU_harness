pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import McuStudio

Item {
    id: root
    property bool engineReady: Workbench.engineStatus === "ready"
    property bool turnRunning: Workbench.turnRunning
    property string providerName: Workbench.provider || Settings.provider || "LLM"
    property string interlockMode: Workbench.interlockMode || "interactive"
    property bool probeConnected: !!(Workbench.probe && Workbench.probe.connected)
    property bool probeHalted: !!(Workbench.probe && Workbench.probe.halted)
    property string probeBackend: (Workbench.probe && Workbench.probe.backend) ? String(Workbench.probe.backend) : "SWD"
    property string deviceName: (Workbench.target && Workbench.target.device) ? String(Workbench.target.device) : "MCU"
    property int taskCount: 0
    property int watchCount: 0
    property int auditCount: 0
    property int streamLines: 0
    property int streamBytes: 0
    property bool streamActive: false

    property real packetPhase: 0.0

    NumberAnimation on packetPhase {
        from: 0.0
        to: 1.0
        duration: 2200
        loops: Animation.Infinite
        running: root.visible && (root.probeConnected || root.turnRunning || root.streamActive) && Theme.animationsEnabled
    }

    onPacketPhaseChanged: busCanvas.requestPaint()
    onEngineReadyChanged: busCanvas.requestPaint()
    onTurnRunningChanged: busCanvas.requestPaint()
    onProbeConnectedChanged: busCanvas.requestPaint()
    onProbeHaltedChanged: busCanvas.requestPaint()
    onStreamActiveChanged: busCanvas.requestPaint()
    onAuditCountChanged: busCanvas.requestPaint()

    Connections {
        target: Theme
        function onIsDarkChanged() { busCanvas.requestPaint() }
    }

    implicitWidth: 720
    implicitHeight: nodesRow.implicitHeight + Theme.s2

    readonly property color agentColor: turnRunning ? Theme.accent : (engineReady ? Theme.hueIndigo : Theme.hueRose)
    readonly property color auditColor: interlockMode === "read_only" ? Theme.hueEmerald : (interlockMode === "auto_safe" ? Theme.hueRose : Theme.hueAmber)
    readonly property color probeColor: !probeConnected ? Theme.textMuted : (probeHalted ? Theme.hueAmber : Theme.hueEmerald)
    readonly property color mcuColor: probeConnected ? Theme.hueCyan : Theme.textSecondary
    readonly property color streamColor: streamActive ? Theme.hueSky : Theme.textMuted

    // Bidirectional Rhine Telemetry Bus Lines + Live Signal Packets
    Canvas {
        id: busCanvas
        anchors.fill: parent
        Component.onCompleted: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
            if (width <= 0 || height <= 0) return
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            var yTop = height * 0.34
            var yBot = height * 0.44
            var cols = 5
            var xs = []
            for (var c = 0; c < cols; ++c) {
                xs.push(((c + 0.5) / cols) * width)
            }

            var segDefs = [
                { active: root.engineReady, clr: root.agentColor.toString(), revClr: root.auditColor.toString() },
                { active: root.engineReady, clr: root.auditColor.toString(), revClr: root.probeColor.toString() },
                { active: root.probeConnected, clr: root.probeColor.toString(), revClr: root.mcuColor.toString() },
                { active: root.probeConnected || root.streamActive, clr: root.mcuColor.toString(), revClr: root.streamColor.toString() }
            ]

            var pad = Math.min(34, width * 0.045)
            for (var i = 0; i < 4; ++i) {
                var x0 = xs[i] + pad
                var x1 = xs[i + 1] - pad
                if (x1 <= x0) continue

                var seg = segDefs[i]

                // Upper forward command lane (Left -> Right)
                ctx.strokeStyle = seg.active ? seg.clr : Theme.alpha(Theme.borderStrong, 0.45).toString()
                ctx.lineWidth = seg.active ? 1.8 : 1.1
                ctx.beginPath()
                if (seg.active) {
                    ctx.moveTo(x0, yTop)
                    ctx.lineTo(x1, yTop)
                } else {
                    for (var dx = x0; dx < x1; dx += 7) {
                        ctx.moveTo(dx, yTop)
                        ctx.lineTo(Math.min(x1, dx + 3.5), yTop)
                    }
                }
                ctx.stroke()

                ctx.beginPath()
                ctx.moveTo(x1 - 5, yTop - 3.5)
                ctx.lineTo(x1, yTop)
                ctx.lineTo(x1 - 5, yTop + 3.5)
                ctx.stroke()

                // Lower telemetry return lane (Right -> Left)
                ctx.strokeStyle = seg.active ? Theme.alpha(Theme.hueCyan, 0.78).toString() : Theme.alpha(Theme.borderStrong, 0.35).toString()
                ctx.lineWidth = seg.active ? 1.5 : 1.0
                ctx.beginPath()
                if (seg.active) {
                    ctx.moveTo(x1, yBot)
                    ctx.lineTo(x0, yBot)
                } else {
                    for (var dx2 = x0; dx2 < x1; dx2 += 7) {
                        ctx.moveTo(dx2, yBot)
                        ctx.lineTo(Math.min(x1, dx2 + 3.5), yBot)
                    }
                }
                ctx.stroke()

                ctx.beginPath()
                ctx.moveTo(x0 + 5, yBot - 3.5)
                ctx.lineTo(x0, yBot)
                ctx.lineTo(x0 + 5, yBot + 3.5)
                ctx.stroke()

                // Live animated telemetry packets
                if (seg.active && Theme.animationsEnabled) {
                    var ph = (root.packetPhase + i * 0.22) % 1.0
                    var pxFwd = x0 + (x1 - x0) * ph
                    ctx.fillStyle = seg.clr
                    ctx.beginPath()
                    ctx.arc(pxFwd, yTop, 3.0, 0, Math.PI * 2)
                    ctx.fill()

                    var pxRev = x1 - (x1 - x0) * ((root.packetPhase + i * 0.31) % 1.0)
                    ctx.fillStyle = Theme.hueCyan.toString()
                    ctx.beginPath()
                    ctx.arc(pxRev, yBot, 2.7, 0, Math.PI * 2)
                    ctx.fill()
                }
            }
        }
    }

    RowLayout {
        id: nodesRow
        anchors.fill: parent
        spacing: 6

        // 1: AI Agent / RPC
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            implicitHeight: c1.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgElevated
            border.color: Theme.alpha(root.agentColor, 0.55)
            border.width: 1

            ColumnLayout {
                id: c1
                anchors.fill: parent
                anchors.margins: Theme.s2 + 2
                spacing: 4

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 5
                    Icon { name: Icons.sparkles; size: 14; color: root.agentColor }
                    Text {
                        text: qsTr("AI AGENT")
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightBold
                        color: Theme.textPrimary
                    }
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.turnRunning ? qsTr("Active Turn") : root.providerName.toUpperCase()
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.weight: Theme.weightSemiBold
                    color: root.agentColor
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.engineReady ? qsTr("RPC Online") : qsTr("Offline")
                    font.family: Theme.fontMono
                    font.pixelSize: 9
                    color: Theme.textMuted
                    elide: Text.ElideRight
                }
            }
        }

        // 2: Interlock & Safety Gate
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            implicitHeight: c2.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgElevated
            border.color: Theme.alpha(root.auditColor, 0.50)
            border.width: 1

            ColumnLayout {
                id: c2
                anchors.fill: parent
                anchors.margins: Theme.s2 + 2
                spacing: 4

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 5
                    Icon { name: Icons.shieldCheck; size: 14; color: root.auditColor }
                    Text {
                        text: qsTr("INTERLOCK")
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightBold
                        color: Theme.textPrimary
                    }
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.interlockMode.toUpperCase()
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.weight: Theme.weightSemiBold
                    color: root.auditColor
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("%1 events").arg(root.auditCount)
                    font.family: Theme.fontMono
                    font.pixelSize: 9
                    color: Theme.textMuted
                    elide: Text.ElideRight
                }
            }
        }

        // 3: SWD Debug Probe
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            implicitHeight: c3.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgElevated
            border.color: Theme.alpha(root.probeColor, 0.55)
            border.width: 1

            ColumnLayout {
                id: c3
                anchors.fill: parent
                anchors.margins: Theme.s2 + 2
                spacing: 4

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 5
                    Icon { name: root.probeConnected ? Icons.plugZap : Icons.unplug; size: 14; color: root.probeColor }
                    Text {
                        text: qsTr("SWD PROBE")
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightBold
                        color: Theme.textPrimary
                    }
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.probeConnected
                        ? (root.probeBackend.toUpperCase() + " · " + (root.probeHalted ? qsTr("Halted") : qsTr("Live")))
                        : qsTr("Disconnected")
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.weight: Theme.weightSemiBold
                    color: root.probeColor
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: "SWD Bus"
                    font.family: Theme.fontMono
                    font.pixelSize: 9
                    color: Theme.textMuted
                }
            }
        }

        // 4: Target MCU & Memory / DWARF Watch
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            implicitHeight: c4.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgElevated
            border.color: Theme.alpha(root.mcuColor, 0.55)
            border.width: 1

            ColumnLayout {
                id: c4
                anchors.fill: parent
                anchors.margins: Theme.s2 + 2
                spacing: 4

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 5
                    Icon { name: Icons.cpu; size: 14; color: root.mcuColor }
                    Text {
                        text: root.deviceName.length > 0 ? root.deviceName : "MCU"
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightBold
                        color: Theme.textPrimary
                        elide: Text.ElideRight
                    }
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("%1 tasks · %2 watch").arg(root.taskCount).arg(root.watchCount)
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.weight: Theme.weightSemiBold
                    color: root.mcuColor
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: "RTOS + DWARF"
                    font.family: Theme.fontMono
                    font.pixelSize: 9
                    color: Theme.textMuted
                }
            }
        }

        // 5: Live RTT / UART Stream
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            implicitHeight: c5.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgElevated
            border.color: Theme.alpha(root.streamColor, 0.55)
            border.width: 1

            ColumnLayout {
                id: c5
                anchors.fill: parent
                anchors.margins: Theme.s2 + 2
                spacing: 4

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 5
                    Icon { name: Icons.terminal; size: 14; color: root.streamColor }
                    Text {
                        text: "RTT / UART"
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightBold
                        color: Theme.textPrimary
                    }
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("%1 lines").arg(root.streamLines)
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.weight: Theme.weightSemiBold
                    color: root.streamColor
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.streamBytes + " B"
                    font.family: Theme.fontMono
                    font.pixelSize: 9
                    color: Theme.textMuted
                }
            }
        }
    }
}
