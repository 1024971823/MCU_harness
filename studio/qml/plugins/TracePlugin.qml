pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property bool compact: width < 560
    signal toastRequested(string msg, string level)
    signal askAgentRequested(string prompt)

    property string activeTab: "hotspots" // "hotspots" | "cycles" | "watchpoints"
    property int sampleCount: 100
    property int cycleDurationMs: 50
    property string wpAccess: "write"

    function toList(v) {
        if (!v) return []
        if (Array.isArray(v)) return v
        if (typeof v === "object" && v.length !== undefined) {
            var arr = []
            for (var i = 0; i < v.length; ++i) arr.push(v[i])
            return arr
        }
        return []
    }

    readonly property var cycObj: Workbench.cycleReport || ({})
    readonly property var profObj: Workbench.pcProfileReport || ({})
    readonly property var wpObj: Workbench.watchpointReport || ({})
    readonly property var funcHotspots: toList(profObj.function_hotspots)
    readonly property var wpSlots: toList(wpObj.watchpoints)

    ScrollView {
        id: scroll
        anchors.fill: parent
        clip: true
        ScrollBar.vertical: AppScrollBar {}
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Item {
            width: scroll.availableWidth
            implicitHeight: mainCol.implicitHeight + Theme.s4 * 2

            ColumnLayout {
                id: mainCol
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: root.compact ? Theme.s3 : Theme.s5
                spacing: Theme.s3

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    IconChip {
                        visible: !root.compact
                        icon: Icons.timer
                        hue: Theme.hueOrange
                        size: 30
                        iconSize: 15
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("DWT Trace & Profiler")
                            font.family: Theme.fontSans
                            font.pixelSize: root.compact ? Theme.textMd : Theme.textLg
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: !root.compact
                            Layout.fillWidth: true
                            text: qsTr("Non-intrusive PC hotspot sampling, DWT_CYCCNT clock estimation & hardware watchpoints")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textXs
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    Pill {
                        compact: true
                        dot: true
                        dotPulsing: Workbench.traceLoading
                        hue: Workbench.traceLoading ? Theme.hueAmber : Theme.hueOrange
                        text: Workbench.traceLoading ? qsTr("Sampling") : qsTr("Non-intrusive")
                    }
                }

                // Underline TabBar
                TabBarLine {
                    Layout.fillWidth: true
                    currentId: root.activeTab
                    tabs: [
                        { id: "hotspots",    label: qsTr("PC Hotspots") },
                        { id: "cycles",      label: qsTr("Cycle Speed") },
                        { id: "watchpoints", label: qsTr("Watchpoints") }
                    ]
                    onTabSelected: function(val) {
                        root.activeTab = val
                        if (val === "watchpoints" && root.wpSlots.length === 0 && !AppInfo.screenshotMode) {
                            Workbench.refreshTraceWatchpoints()
                        }
                    }
                }

                // TAB 1: PC Sampling Hotspots
                Rectangle {
                    visible: root.activeTab === "hotspots"
                    Layout.fillWidth: true
                    implicitHeight: hotspotCol.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.alpha(Theme.hueOrange, 0.28)
                    border.width: 1

                    ColumnLayout {
                        id: hotspotCol
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Chip {
                                text: "50"
                                active: root.sampleCount === 50
                                hue: Theme.hueOrange
                                onClicked: root.sampleCount = 50
                            }
                            Chip {
                                text: "100"
                                active: root.sampleCount === 100
                                hue: Theme.hueOrange
                                onClicked: root.sampleCount = 100
                            }
                            Chip {
                                text: "200"
                                active: root.sampleCount === 200
                                hue: Theme.hueOrange
                                onClicked: root.sampleCount = 200
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "primary"
                                iconName: Icons.activity
                                loading: Workbench.traceLoading
                                text: qsTr("Sample PC")
                                onClicked: Workbench.runTraceProfilePc(root.sampleCount, 1.0)
                            }

                            AppButton {
                                visible: root.funcHotspots.length > 0
                                buttonSize: "sm"
                                variant: "secondary"
                                iconName: Icons.sparkles
                                text: qsTr("Ask AI")
                                onClicked: {
                                    var lines = []
                                    var cnt = Math.min(8, root.funcHotspots.length)
                                    for (var i = 0; i < cnt; ++i) {
                                        var h = root.funcHotspots[i]
                                        lines.push(String(h.symbol || "?") + ": " + Number(h.active_percent || 0).toFixed(1) + "% (" + (h.hits || 0) + " hits)")
                                    }
                                    root.askAgentRequested(qsTr("Analyze DWT_PCSR hotspots and suggest optimization:\n") + lines.join("\n"))
                                }
                            }
                        }

                        // Summary line
                        Rectangle {
                            visible: root.profObj.total_samples !== undefined && !root.profObj.error
                            Layout.fillWidth: true
                            implicitHeight: profSumRow.implicitHeight + Theme.s2 * 2
                            radius: Theme.radiusMd
                            color: Theme.bgElevated
                            border.color: Theme.border
                            border.width: 1

                            RowLayout {
                                id: profSumRow
                                anchors.fill: parent
                                anchors.margins: Theme.s2
                                spacing: Theme.s2

                                Text {
                                    Layout.fillWidth: true
                                    text: String(root.profObj.summary || qsTr("%1/%2 active samples · %3 unique PCs")
                                        .arg(root.profObj.valid_samples || 0)
                                        .arg(root.profObj.total_samples || 0)
                                        .arg(root.profObj.unique_pcs || 0))
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textSecondary
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }

                        EmptyState {
                            Layout.fillWidth: true
                            visible: root.funcHotspots.length === 0
                            iconName: Icons.timer
                            title: root.profObj.error ? String(root.profObj.error) : qsTr("No PC profile captured yet")
                            description: qsTr("Click Sample PC to poll DWT_PCSR without halting the Cortex-M core.")
                        }

                        Repeater {
                            model: root.funcHotspots
                            delegate: Rectangle {
                                id: fnCard
                                required property int index
                                required property var modelData
                                readonly property real pct: Math.max(0, Math.min(100, Number(modelData.active_percent || modelData.percent || 0)))

                                Layout.fillWidth: true
                                implicitHeight: fnCol.implicitHeight + Theme.s2 * 2
                                radius: Theme.radiusMd
                                color: Theme.bgElevated
                                border.color: Theme.border
                                border.width: 1

                                ColumnLayout {
                                    id: fnCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    spacing: 4

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: String(fnCard.modelData.symbol || "<unknown>")
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textSm
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                            elide: Text.ElideMiddle
                                        }

                                        Text {
                                            text: fnCard.pct.toFixed(1) + "% (" + (fnCard.modelData.hits || 0) + ")"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.hueOrange
                                        }
                                    }

                                    AppProgressBar {
                                        Layout.fillWidth: true
                                        barHeight: 5
                                        fillColor: Theme.hueOrange
                                        from: 0
                                        to: 100
                                        value: fnCard.pct
                                    }

                                    Text {
                                        visible: !!(fnCard.modelData.file)
                                        Layout.fillWidth: true
                                        text: String(fnCard.modelData.file || "") + (fnCard.modelData.line ? (":" + fnCard.modelData.line) : "")
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textMuted
                                        elide: Text.ElideMiddle
                                    }
                                }
                            }
                        }
                    }
                }

                // TAB 2: DWT Cycle Speed
                Rectangle {
                    visible: root.activeTab === "cycles"
                    Layout.fillWidth: true
                    implicitHeight: cycCol.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.alpha(Theme.hueCyan, 0.28)
                    border.width: 1

                    ColumnLayout {
                        id: cycCol
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Chip {
                                text: "20 ms"
                                active: root.cycleDurationMs === 20
                                hue: Theme.hueCyan
                                onClicked: root.cycleDurationMs = 20
                            }
                            Chip {
                                text: "50 ms"
                                active: root.cycleDurationMs === 50
                                hue: Theme.hueCyan
                                onClicked: root.cycleDurationMs = 50
                            }
                            Chip {
                                text: "100 ms"
                                active: root.cycleDurationMs === 100
                                hue: Theme.hueCyan
                                onClicked: root.cycleDurationMs = 100
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "primary"
                                iconName: Icons.gauge
                                loading: Workbench.traceLoading
                                text: qsTr("Measure SYSCLK")
                                onClicked: Workbench.runTraceMeasureCycles(root.cycleDurationMs, 0)
                            }
                        }

                        EmptyState {
                            Layout.fillWidth: true
                            visible: root.cycObj.estimated_mhz === undefined
                            iconName: Icons.gauge
                            title: root.cycObj.error ? String(root.cycObj.error) : qsTr("No cycle measurement yet")
                            description: qsTr("Measures DWT_CYCCNT delta without stopping execution to estimate real core clock.")
                        }

                        ColumnLayout {
                            visible: root.cycObj.estimated_mhz !== undefined
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Text {
                                    text: Number(root.cycObj.estimated_mhz || 0).toFixed(2) + " MHz"
                                    font.family: Theme.fontMono
                                    font.pixelSize: 24
                                    font.weight: Theme.weightSemiBold
                                    color: Theme.textPrimary
                                }

                                Item { Layout.fillWidth: true }

                                Badge {
                                    compact: true
                                    text: root.cycObj.cyccnt_advancing ? qsTr("Advancing") : qsTr("Stalled")
                                    variant: root.cycObj.cyccnt_advancing ? "success" : "danger"
                                }
                            }

                            KeyValueRow {
                                label: qsTr("Delta Cycles")
                                value: String(root.cycObj.delta_cycles || 0)
                                monospace: true
                            }
                            KeyValueRow {
                                label: qsTr("Window")
                                value: Number(root.cycObj.elapsed_ms || 0).toFixed(2) + " ms"
                                monospace: true
                            }
                            Text {
                                visible: !!(root.cycObj.window_precision_note)
                                Layout.fillWidth: true
                                text: String(root.cycObj.window_precision_note || "")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                color: Theme.textMuted
                                wrapMode: Text.WordWrap
                            }
                        }
                    }
                }

                // TAB 3: Hardware Watchpoints
                Rectangle {
                    visible: root.activeTab === "watchpoints"
                    Layout.fillWidth: true
                    implicitHeight: wpCol.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.alpha(Theme.hueRose, 0.28)
                    border.width: 1

                    ColumnLayout {
                        id: wpCol
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            AppTextField {
                                id: wpTargetField
                                Layout.fillWidth: true
                                monospace: true
                                placeholderText: qsTr("Symbol or 0x20000100")
                                onAccepted: {
                                    if (text.trim().length > 0) {
                                        Workbench.setTraceWatchpoint(text.trim(), root.wpAccess, 0)
                                    }
                                }
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "primary"
                                text: qsTr("Set")
                                enabled: wpTargetField.text.trim().length > 0 && !Workbench.traceLoading
                                onClicked: Workbench.setTraceWatchpoint(wpTargetField.text.trim(), root.wpAccess, 0)
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Chip {
                                text: qsTr("Write")
                                active: root.wpAccess === "write"
                                hue: Theme.hueRose
                                onClicked: root.wpAccess = "write"
                            }
                            Chip {
                                text: qsTr("Read")
                                active: root.wpAccess === "read"
                                hue: Theme.hueAmber
                                onClicked: root.wpAccess = "read"
                            }
                            Chip {
                                text: qsTr("R/W")
                                active: root.wpAccess === "rw"
                                hue: Theme.hueViolet
                                onClicked: root.wpAccess = "rw"
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "secondary"
                                iconName: Icons.refresh
                                text: qsTr("Refresh")
                                onClicked: Workbench.refreshTraceWatchpoints()
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "secondary"
                                iconName: Icons.trash
                                text: qsTr("Clear All")
                                onClicked: Workbench.clearTraceWatchpoints(-1)
                            }
                        }

                        EmptyState {
                            Layout.fillWidth: true
                            visible: root.wpSlots.length === 0
                            iconName: Icons.eye
                            title: root.wpObj.error ? String(root.wpObj.error) : qsTr("No watchpoints loaded")
                            description: qsTr("Enter a variable expression or RAM address to arm a DWT comparator without halting CPU.")
                        }

                        Repeater {
                            model: root.wpSlots
                            delegate: Rectangle {
                                id: wpRow
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: wpRowLayout.implicitHeight + Theme.s2 * 2
                                radius: Theme.radiusMd
                                color: Theme.bgElevated
                                border.color: wpRow.modelData.matched
                                    ? Theme.alpha(Theme.hueRose, 0.55)
                                    : (wpRow.modelData.active ? Theme.alpha(Theme.accent, 0.4) : Theme.border)
                                border.width: 1

                                RowLayout {
                                    id: wpRowLayout
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    spacing: Theme.s2

                                    Text {
                                        text: "#" + wpRow.modelData.slot
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textMuted
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1
                                        Text {
                                            Layout.fillWidth: true
                                            text: wpRow.modelData.active
                                                ? String(wpRow.modelData.address_hex || "")
                                                : qsTr("Free Comparator")
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textSm
                                            color: wpRow.modelData.active ? Theme.textPrimary : Theme.textMuted
                                        }
                                        Text {
                                            visible: !!wpRow.modelData.active
                                            Layout.fillWidth: true
                                            text: String(wpRow.modelData.access || "write").toUpperCase() + " · " + (wpRow.modelData.size_bytes || 4) + "B"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textSecondary
                                        }
                                    }

                                    Badge {
                                        compact: true
                                        text: wpRow.modelData.matched ? qsTr("Matched") : (wpRow.modelData.active ? qsTr("Armed") : qsTr("Idle"))
                                        variant: wpRow.modelData.matched ? "danger" : (wpRow.modelData.active ? "accent" : "neutral")
                                    }

                                    IconButton {
                                        visible: !!wpRow.modelData.active
                                        buttonSize: 22
                                        iconSize: 12
                                        iconName: Icons.close
                                        iconColor: Theme.textMuted
                                        tooltipText: qsTr("Clear slot")
                                        onClicked: Workbench.clearTraceWatchpoints(Number(wpRow.modelData.slot))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
