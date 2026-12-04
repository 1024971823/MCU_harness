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
        duration: 2400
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

    implicitWidth: 760
    implicitHeight: nodesRow.implicitHeight + Theme.s2

    readonly property color agentColor: turnRunning ? Theme.accent : (engineReady ? Theme.hueIndigo : Theme.hueRose)
    readonly property color auditColor: interlockMode === "read_only" ? Theme.hueEmerald : (interlockMode === "auto_safe" ? Theme.hueRose : Theme.hueAmber)
    readonly property color probeColor: !probeConnected ? Theme.textMuted : (probeHalted ? Theme.hueAmber : Theme.hueEmerald)
    readonly property color mcuColor: probeConnected ? Theme.hueCyan : Theme.textSecondary
    readonly property color streamColor: streamActive ? Theme.hueSky : Theme.textMuted

    readonly property var nodesModel: [
        {
            icon: Icons.sparkles,
            hue: root.agentColor,
            title: qsTr("AI Agent"),
            status: root.turnRunning ? qsTr("Active Turn") : root.providerName,
            detail: root.engineReady ? qsTr("RPC online") : qsTr("Offline")
        },
        {
            icon: Icons.shieldCheck,
            hue: root.auditColor,
            title: qsTr("Safety Gate"),
            status: root.interlockMode === "read_only" ? qsTr("Read-Only") : (root.interlockMode === "auto_safe" ? qsTr("Auto-Safe") : qsTr("Interactive")),
            detail: root.auditCount + qsTr(" audited")
        },
        {
            icon: Icons.plugZap,
            hue: root.probeColor,
            title: qsTr("Probe"),
            status: root.probeConnected ? root.probeBackend.toUpperCase() : qsTr("Disconnected"),
            detail: root.probeConnected ? (root.probeHalted ? qsTr("Halted") : qsTr("Running")) : qsTr("No link")
        },
        {
            icon: Icons.cpu,
            hue: root.mcuColor,
            title: root.deviceName,
            status: root.taskCount > 0 ? (root.taskCount + qsTr(" tasks")) : qsTr("Target core"),
            detail: root.watchCount + qsTr(" watches")
        },
        {
            icon: Icons.terminal,
            hue: root.streamColor,
            title: qsTr("Telemetry"),
            status: root.streamActive ? qsTr("Streaming") : qsTr("Standby"),
            detail: root.streamLines + qsTr(" lines")
        }
    ]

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

            var yTop = height * 0.36
            var yBot = height * 0.64
            var cols = 5
            var spacing = 24
            var nodeW = (width - spacing * (cols - 1)) / cols
            if (nodeW <= 20) return

            var segDefs = [
                { active: root.engineReady, clr: root.agentColor.toString() },
                { active: root.engineReady, clr: root.auditColor.toString() },
                { active: root.probeConnected, clr: root.probeColor.toString() },
                { active: root.probeConnected || root.streamActive, clr: root.mcuColor.toString() }
            ]

            for (var i = 0; i < cols - 1; ++i) {
                var x0 = (i * (nodeW + spacing)) + nodeW + 3
                var x1 = ((i + 1) * (nodeW + spacing)) - 3
                if (x1 <= x0 + 6) continue

                var seg = segDefs[i]
                var idleLine = Theme.alpha(Theme.borderStrong, 0.55).toString()

                // Forward lane (Left -> Right)
                ctx.strokeStyle = seg.active ? seg.clr : idleLine
                ctx.lineWidth = seg.active ? 1.5 : 1.0
                ctx.beginPath()
                if (seg.active) {
                    ctx.moveTo(x0, yTop)
                    ctx.lineTo(x1, yTop)
                } else {
                    for (var dx = x0; dx < x1; dx += 6) {
                        ctx.moveTo(dx, yTop)
                        ctx.lineTo(Math.min(x1, dx + 3), yTop)
                    }
                }
                ctx.stroke()

                ctx.beginPath()
                ctx.moveTo(x1 - 4, yTop - 3)
                ctx.lineTo(x1, yTop)
                ctx.lineTo(x1 - 4, yTop + 3)
                ctx.stroke()

                // Return telemetry lane (Right -> Left)
                ctx.strokeStyle = seg.active ? Theme.alpha(Theme.hueCyan, 0.72).toString() : Theme.alpha(Theme.borderStrong, 0.4).toString()
                ctx.lineWidth = seg.active ? 1.4 : 1.0
                ctx.beginPath()
                if (seg.active) {
                    ctx.moveTo(x1, yBot)
                    ctx.lineTo(x0, yBot)
                } else {
                    for (var dx2 = x0; dx2 < x1; dx2 += 6) {
                        ctx.moveTo(dx2, yBot)
                        ctx.lineTo(Math.min(x1, dx2 + 3), yBot)
                    }
                }
                ctx.stroke()

                ctx.beginPath()
                ctx.moveTo(x0 + 4, yBot - 3)
                ctx.lineTo(x0, yBot)
                ctx.lineTo(x0 + 4, yBot + 3)
                ctx.stroke()

                if (seg.active && Theme.animationsEnabled) {
                    var ph = (root.packetPhase + i * 0.22) % 1.0
                    var pxFwd = x0 + (x1 - x0) * ph
                    ctx.fillStyle = seg.clr
                    ctx.beginPath()
                    ctx.arc(pxFwd, yTop, 2.5, 0, Math.PI * 2)
                    ctx.fill()

                    var pxRev = x1 - (x1 - x0) * ((root.packetPhase + i * 0.31) % 1.0)
                    ctx.fillStyle = Theme.hueCyan.toString()
                    ctx.beginPath()
                    ctx.arc(pxRev, yBot, 2.2, 0, Math.PI * 2)
                    ctx.fill()
                }
            }
        }
    }

    RowLayout {
        id: nodesRow
        anchors.fill: parent
        spacing: 24

        Repeater {
            model: root.nodesModel

            delegate: Rectangle {
                id: nodeBox
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                implicitHeight: nodeCol.implicitHeight + Theme.s3 * 2
                radius: Theme.radiusLg
                color: Theme.bgSurface
                border.color: Theme.border
                border.width: 1

                ColumnLayout {
                    id: nodeCol
                    anchors.fill: parent
                    anchors.margins: Theme.s3
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        Icon {
                            name: nodeBox.modelData.icon
                            size: 13
                            color: nodeBox.modelData.hue
                        }
                        Text {
                            Layout.fillWidth: true
                            text: nodeBox.modelData.title
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: nodeBox.modelData.status
                        font.family: Theme.fontMono
                        font.pixelSize: Theme.textXs
                        color: nodeBox.modelData.hue
                        elide: Text.ElideRight
                    }

                    Text {
                        Layout.fillWidth: true
                        text: nodeBox.modelData.detail
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textXs
                        color: Theme.textMuted
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }
}
