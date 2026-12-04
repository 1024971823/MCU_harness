pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property string section: "stacks" // "stacks" | "tasks" | "flow"

    signal askAgentRequested(string prompt)
    signal openPluginRequested(string pluginId)

    property string flowSourceFilter: "all" // "all" | "rtt" | "uart" | "audit" | "engine"
    property int _rev: 0

    readonly property var targetObj: Workbench.target || ({})
    readonly property var probeObj: Workbench.probe || ({})
    readonly property var rtosObj: Workbench.rtos || ({})
    readonly property var rttObj: Workbench.rtt || ({})
    readonly property var uartObj: Workbench.uart || ({})

    // Hidden model proxies for reactive binding under ComponentBehavior: Bound
    Item {
        visible: false
        Repeater {
            id: tasksProxy
            model: Workbench.rtosTasksModel
            onCountChanged: root._rev++
            delegate: Item {
                required property string name
                required property string tcbAddress
                required property string state
                required property int priority
                required property real stackSizeBytes
                required property real stackFreeMinBytes
                required property real stackUsedPeakPct
                required property bool isCurrent
            }
        }
        Repeater {
            id: watchProxy
            model: Workbench.watchModel
            onCountChanged: root._rev++
            delegate: Item {
                required property string expr
                required property string typeName
                required property string display
                required property string hex
                required property string error
                required property bool changed
            }
        }
        Repeater {
            id: rttProxy
            model: Workbench.rttLogModel
            onCountChanged: root._rev++
            delegate: Item {
                required property real seq
                required property real timestamp
                required property string timeText
                required property string text
                required property string level
            }
        }
        Repeater {
            id: uartProxy
            model: Workbench.uartLogModel
            onCountChanged: root._rev++
            delegate: Item {
                required property real seq
                required property real timestamp
                required property string timeText
                required property string text
                required property string level
            }
        }
        Repeater {
            id: engineProxy
            model: Workbench.engineLogModel
            onCountChanged: root._rev++
            delegate: Item {
                required property real seq
                required property real timestamp
                required property string timeText
                required property string text
                required property string level
            }
        }
        Repeater {
            id: auditProxy
            model: Workbench.auditModel
            onCountChanged: root._rev++
            delegate: Item {
                required property real seq
                required property real timestamp
                required property string timeText
                required property string operation
                required property string target
                required property string level
                required property bool allowed
                required property string detail
            }
        }
    }

    Connections {
        target: Workbench.rtosTasksModel
        function onDataChanged() { root._rev++ }
        function onModelReset() { root._rev++ }
    }
    Connections {
        target: Workbench.watchModel
        function onDataChanged() { root._rev++ }
        function onModelReset() { root._rev++ }
    }
    Connections {
        target: Workbench.rttLogModel
        function onRowsInserted() { root._rev++ }
        function onModelReset() { root._rev++ }
    }
    Connections {
        target: Workbench.uartLogModel
        function onRowsInserted() { root._rev++ }
        function onModelReset() { root._rev++ }
    }
    Connections {
        target: Workbench.auditModel
        function onModelReset() { root._rev++ }
    }

    readonly property var rtosAgg: {
        var rev = root._rev
        void(rev)
        var tasks = []
        var barItems = []
        var totalSize = 0
        var totalUsed = 0
        var minFree = -1
        var peakPct = 0
        var peakName = ""
        var runningCnt = 0
        var readyCnt = 0
        var blockedCnt = 0
        var otherCnt = 0

        for (var i = 0; i < tasksProxy.count; ++i) {
            var it = tasksProxy.itemAt(i)
            if (!it) continue
            var sz = Number(it["stackSizeBytes"] || 0)
            var fr = Number(it["stackFreeMinBytes"] || 0)
            var used = Math.max(0, sz - fr)
            var pct = Number(it["stackUsedPeakPct"] || 0)
            var st = String(it["state"] || "UNKNOWN").toUpperCase()
            var nm = String(it["name"] || "")

            totalSize += sz
            totalUsed += used
            if (sz > 0 && (minFree < 0 || fr < minFree)) minFree = fr
            if (pct >= peakPct) {
                peakPct = pct
                peakName = nm
            }

            if (st === "RUNNING") runningCnt++
            else if (st === "READY") readyCnt++
            else if (st === "BLOCKED" || st === "SUSPENDED") blockedCnt++
            else otherCnt++

            tasks.push({
                name: nm,
                tcbAddress: String(it["tcbAddress"] || ""),
                state: st,
                priority: Number(it["priority"] || 0),
                stackSizeBytes: sz,
                stackFreeMinBytes: fr,
                stackUsedBytes: used,
                stackUsedPeakPct: pct,
                isCurrent: !!it["isCurrent"]
            })

            barItems.push({
                label: nm,
                pct: pct,
                detail: pct.toFixed(1) + "%"
            })
        }

        var byPrio = tasks.slice().sort(function(a, b) { return b.priority - a.priority })
        var aggPct = totalSize > 0 ? (totalUsed / totalSize) * 100.0 : 0.0

        return ({
            tasks: tasks,
            byPriority: byPrio,
            barItems: barItems,
            totalSize: totalSize,
            totalUsed: totalUsed,
            totalFree: Math.max(0, totalSize - totalUsed),
            minFree: minFree < 0 ? 0 : minFree,
            aggPct: aggPct,
            peakPct: peakPct,
            peakName: peakName,
            runningCnt: runningCnt,
            readyCnt: readyCnt,
            blockedCnt: blockedCnt,
            otherCnt: otherCnt
        })
    }

    readonly property var flowFeed: {
        var rev = root._rev
        var filt = root.flowSourceFilter
        void(rev)
        var events = []

        function collectLog(proxy, src, label, clr) {
            if (filt !== "all" && filt !== src) return
            var n = proxy.count
            var start = Math.max(0, n - 40)
            for (var i = start; i < n; ++i) {
                var it = proxy.itemAt(i)
                if (!it) continue
                events.push({
                    source: label,
                    sourceKey: src,
                    color: clr,
                    timestamp: Number(it["timestamp"] || 0),
                    timeText: String(it["timeText"] || "-"),
                    level: String(it["level"] || "info"),
                    headline: String(it["text"] || ""),
                    detail: ""
                })
            }
        }

        collectLog(rttProxy, "rtt", "RTT", Theme.hueEmerald)
        collectLog(uartProxy, "uart", "UART", Theme.hueSky)
        collectLog(engineProxy, "engine", "RPC", Theme.hueIndigo)

        if (filt === "all" || filt === "audit") {
            for (var a = 0; a < auditProxy.count; ++a) {
                var au = auditProxy.itemAt(a)
                if (!au) continue
                var ok = !!au["allowed"]
                events.push({
                    source: qsTr("Audit"),
                    sourceKey: "audit",
                    color: ok ? Theme.hueAmber : Theme.hueRose,
                    timestamp: Number(au["timestamp"] || 0),
                    timeText: String(au["timeText"] || "-"),
                    level: ok ? "info" : "error",
                    headline: String(au["operation"] || "") + " → " + String(au["target"] || ""),
                    detail: String(au["detail"] || "")
                })
            }
        }

        events.sort(function(x, y) { return y.timestamp - x.timestamp })
        return events.slice(0, 80)
    }

    onRtosAggChanged: {
        stackMapCanvas.requestPaint()
        taskDonutCanvas.requestPaint()
    }
    onSectionChanged: {
        if (section === "stacks") stackMapCanvas.requestPaint()
        if (section === "tasks") taskDonutCanvas.requestPaint()
    }

    Connections {
        target: Theme
        function onIsDarkChanged() {
            stackMapCanvas.requestPaint()
            taskDonutCanvas.requestPaint()
        }
    }

    ScrollView {
        id: scroll
        anchors.fill: parent
        clip: true
        ScrollBar.vertical: AppScrollBar {}
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Item {
            width: scroll.availableWidth
            implicitHeight: mainCol.implicitHeight + Theme.s8 * 2

            ColumnLayout {
                id: mainCol
                anchors.top: parent.top
                anchors.topMargin: Theme.s6
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width - Theme.s6 * 2, 920)
                spacing: Theme.s6

                // =============================================================
                // SUB-VIEW 1: STACKS VISUALIZATION ("stacks")
                // =============================================================
                ColumnLayout {
                    visible: root.section === "stacks"
                    Layout.fillWidth: true
                    spacing: Theme.s5

                    // Clean section header
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s3

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Task Stack Watermarks")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXl
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Allocated bytes, peak high-watermark consumption, and safety headroom")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                color: Theme.textSecondary
                                elide: Text.ElideRight
                            }
                        }

                        AppButton {
                            buttonSize: "sm"
                            variant: "secondary"
                            iconName: Icons.refresh
                            text: qsTr("Refresh")
                            onClicked: Workbench.refreshSnapshot()
                        }

                        GradientButton {
                            buttonSize: "sm"
                            iconName: Icons.sparkles
                            text: qsTr("Analyze Stack Risk")
                            onClicked: root.askAgentRequested(qsTr("Inspect RTOS task stack watermarks and identify overflow risks"))
                        }
                    }

                    EmptyState {
                        visible: root.rtosAgg.tasks.length === 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 260
                        iconName: root.rtosObj.elfMismatch ? Icons.triangleAlert : Icons.gauge
                        title: root.rtosObj.elfMismatch
                            ? qsTr("MCU Firmware Mismatch")
                            : (root.rtosObj.rtos && root.rtosObj.probeConnected === false
                                ? qsTr("Detected %1 in ELF — Connect Probe").arg(root.rtosObj.rtos)
                                : qsTr("No Active RTOS Stack Telemetry"))
                        description: root.rtosObj.elfMismatch
                            ? (root.rtosObj.elfMismatchDetail || qsTr("Flash the current ELF image onto the target MCU so RTOS symbols match."))
                            : qsTr("Connect the debug probe to a target with ELF symbols and FreeRTOS/ThreadX/Zephyr tasks to visualize live stack usage.")
                        actionText: root.rtosObj.elfMismatch
                            ? (Workbench.flashing ? qsTr("Flashing…") : qsTr("Flash Current ELF"))
                            : qsTr("Open Probe & Target")
                        actionIcon: root.rtosObj.elfMismatch ? Icons.download : Icons.plugZap
                        onActionTriggered: {
                            if (root.rtosObj.elfMismatch) {
                                Workbench.probeFlash(
                                    Workbench.target.elfPath || "",
                                    "",
                                    true,
                                    true,
                                    true,
                                    Settings.probeBackend || "jlink",
                                    Workbench.target.device || ""
                                )
                            } else {
                                root.openPluginRequested("probe")
                            }
                        }
                    }

                    // Gauges + clean typographic KPI row (no nested card cages)
                    RowLayout {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        spacing: Theme.s6

                        OrbitalGauge {
                            size: 108
                            value: root.rtosAgg.peakPct
                            accentColor: root.rtosAgg.peakPct >= 85
                                ? Theme.hueRose
                                : (root.rtosAgg.peakPct >= 70 ? Theme.hueAmber : Theme.hueEmerald)
                            valueText: root.rtosAgg.peakPct.toFixed(1) + "%"
                            subText: qsTr("Peak")
                            label: root.rtosAgg.peakName.length > 0 ? root.rtosAgg.peakName : qsTr("Peak task")
                        }

                        OrbitalGauge {
                            size: 108
                            value: root.rtosAgg.aggPct
                            accentColor: Theme.hueCyan
                            valueText: root.rtosAgg.aggPct.toFixed(1) + "%"
                            subText: qsTr("Pool")
                            label: qsTr("Total stack pool")
                        }

                        GridLayout {
                            Layout.fillWidth: true
                            columns: 2
                            columnSpacing: Theme.s5
                            rowSpacing: Theme.s4

                            Repeater {
                                model: [
                                    { title: qsTr("Allocated stack pool"), val: Math.round(root.rtosAgg.totalSize) + " B", sub: qsTr("Across %1 tasks").arg(root.rtosAgg.tasks.length), hue: Theme.textPrimary },
                                    { title: qsTr("Peak consumed"), val: Math.round(root.rtosAgg.totalUsed) + " B", sub: qsTr("High-watermark sum"), hue: Theme.accent },
                                    { title: qsTr("Min task headroom"), val: Math.round(root.rtosAgg.minFree) + " B", sub: root.rtosAgg.peakName, hue: root.rtosAgg.peakPct >= 85 ? Theme.hueRose : Theme.hueEmerald },
                                    { title: qsTr("Free reserve"), val: Math.round(root.rtosAgg.totalFree) + " B", sub: qsTr("Remaining headroom"), hue: Theme.hueCyan }
                                ]

                                delegate: ColumnLayout {
                                    id: kpiCell
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.preferredWidth: 1
                                    spacing: 2

                                    Text {
                                        text: kpiCell.modelData.title
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textMuted
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: kpiCell.modelData.val
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textLg
                                        font.weight: Theme.weightSemiBold
                                        color: kpiCell.modelData.hue
                                    }
                                    Text {
                                        text: kpiCell.modelData.sub
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    Divider { visible: root.rtosAgg.tasks.length > 0; Layout.fillWidth: true }

                    // Proportional Stack Memory Map + Per-task Bars
                    ColumnLayout {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        spacing: Theme.s4

                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Proportional Stack Memory Map")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textMd
                                font.weight: Theme.weightMedium
                                color: Theme.textPrimary
                            }
                            Text {
                                text: qsTr("Solid = Peak used · Tinted = Free headroom")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                color: Theme.textMuted
                            }
                        }

                        Canvas {
                            id: stackMapCanvas
                            Layout.fillWidth: true
                            Layout.preferredHeight: 60
                            Component.onCompleted: requestPaint()
                            onWidthChanged: requestPaint()

                            onPaint: {
                                if (width <= 0 || height <= 0) return
                                var ctx = getContext("2d")
                                ctx.clearRect(0, 0, width, height)
                                var tasks = root.rtosAgg.tasks
                                var tot = root.rtosAgg.totalSize
                                if (!tasks || tasks.length === 0 || tot <= 0) return

                                var gap = 6
                                var availW = width - gap * Math.max(0, tasks.length - 1)
                                var curX = 0
                                var barH = 34

                                for (var i = 0; i < tasks.length; ++i) {
                                    var t = tasks[i]
                                    var w = Math.max(24, (t.stackSizeBytes / tot) * availW)
                                    var clr = t.stackUsedPeakPct >= 85
                                        ? Theme.hueRose
                                        : (t.stackUsedPeakPct >= 70 ? Theme.hueAmber : Theme.hueEmerald)

                                    ctx.fillStyle = Theme.alpha(clr, Theme.isDark ? 0.14 : 0.10).toString()
                                    ctx.strokeStyle = Theme.alpha(clr, 0.55).toString()
                                    ctx.lineWidth = 1
                                    ctx.fillRect(curX, 0, w, barH)
                                    ctx.strokeRect(curX + 0.5, 0.5, w - 1, barH - 1)

                                    var usedW = Math.max(2, (w - 2) * (Math.min(100, t.stackUsedPeakPct) / 100.0))
                                    ctx.fillStyle = clr.toString()
                                    ctx.fillRect(curX + 1, 1, usedW, barH - 2)

                                    ctx.fillStyle = Theme.textSecondary.toString()
                                    ctx.font = "500 10px monospace"
                                    var lbl = t.name.length > 10 && w < 90 ? t.name.slice(0, 8) + "…" : t.name
                                    ctx.fillText(lbl, curX + 2, barH + 15)

                                    curX += w + gap
                                }
                            }
                        }

                        TelemetryBarChart {
                            Layout.fillWidth: true
                            title: qsTr("Per-Task Stack Utilization")
                            items: root.rtosAgg.barItems
                            warnThreshold: 70
                            dangerThreshold: 85
                        }
                    }

                    // Stack Hazard Banners (only if present)
                    Repeater {
                        model: Workbench.rtosHazardsModel

                        delegate: Rectangle {
                            id: stkHazCard
                            required property string severity
                            required property string code
                            required property string taskName
                            required property string message
                            readonly property bool isCritical: severity === "critical" || severity === "error"
                            readonly property color hClr: isCritical ? Theme.hueRose : Theme.hueAmber

                            Layout.fillWidth: true
                            implicitHeight: stkHazCol.implicitHeight + Theme.s3 * 2
                            radius: Theme.radiusMd
                            color: Theme.alpha(hClr, Theme.isDark ? 0.10 : 0.06)
                            border.color: Theme.alpha(hClr, 0.40)
                            border.width: 1

                            RowLayout {
                                id: stkHazCol
                                anchors.fill: parent
                                anchors.margins: Theme.s3
                                spacing: Theme.s3

                                Icon { name: Icons.triangleAlert; size: 15; color: stkHazCard.hClr }
                                Badge { text: stkHazCard.code; variant: stkHazCard.isCritical ? "danger" : "warning"; compact: true }
                                Text {
                                    Layout.fillWidth: true
                                    text: (stkHazCard.taskName.length > 0 ? ("[" + stkHazCard.taskName + "] ") : "") + stkHazCard.message
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textSm
                                    color: Theme.textPrimary
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }

                // =============================================================
                // SUB-VIEW 2: TASKS VISUALIZATION ("tasks")
                // =============================================================
                ColumnLayout {
                    visible: root.section === "tasks"
                    Layout.fillWidth: true
                    spacing: Theme.s5

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s3

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("RTOS Tasks & Scheduler")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXl
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("%1 · Tick %2 · Current: %3")
                                    .arg(root.rtosObj.rtos || "RTOS")
                                    .arg(root.rtosObj.tickCount !== undefined && root.rtosObj.tickCount !== null ? root.rtosObj.tickCount : "—")
                                    .arg(root.rtosObj.currentTask || "—")
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textXs
                                color: Theme.textSecondary
                                elide: Text.ElideRight
                            }
                        }

                        RowLayout {
                            spacing: 6
                            StatusDot {
                                size: 6
                                color: root.rtosObj.schedulerRunning === true ? Theme.hueEmerald : Theme.textMuted
                                pulsing: root.rtosObj.schedulerRunning === true
                            }
                            Text {
                                text: root.rtosObj.schedulerRunning === true ? qsTr("Scheduler Running") : qsTr("Scheduler Idle")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                color: Theme.textSecondary
                            }
                        }

                        AppButton {
                            buttonSize: "sm"
                            variant: "secondary"
                            iconName: Icons.cpu
                            text: qsTr("Open RTOS Panel")
                            onClicked: root.openPluginRequested("rtos")
                        }
                    }

                    EmptyState {
                        visible: root.rtosAgg.tasks.length === 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 260
                        iconName: root.rtosObj.elfMismatch ? Icons.triangleAlert : Icons.layers
                        title: root.rtosObj.elfMismatch
                            ? qsTr("MCU Firmware Mismatch")
                            : (root.rtosObj.rtos && root.rtosObj.probeConnected === false
                                ? qsTr("Detected %1 in ELF — Connect Probe").arg(root.rtosObj.rtos)
                                : qsTr("No RTOS Tasks Discovered"))
                        description: root.rtosObj.elfMismatch
                            ? (root.rtosObj.elfMismatchDetail || qsTr("Flash the current ELF image onto the target MCU so RTOS symbols match."))
                            : qsTr("Start an RTOS firmware session to inspect task state transitions, priorities, and TCB pointers.")
                        actionText: root.rtosObj.elfMismatch
                            ? (Workbench.flashing ? qsTr("Flashing…") : qsTr("Flash Current ELF"))
                            : qsTr("Open RTOS Panel")
                        actionIcon: root.rtosObj.elfMismatch ? Icons.download : Icons.layers
                        onActionTriggered: {
                            if (root.rtosObj.elfMismatch) {
                                Workbench.probeFlash(
                                    Workbench.target.elfPath || "",
                                    "",
                                    true,
                                    true,
                                    true,
                                    Settings.probeBackend || "jlink",
                                    Workbench.target.device || ""
                                )
                            } else {
                                root.openPluginRequested("rtos")
                            }
                        }
                    }

                    // Donut State Breakdown + Priority Ladder
                    RowLayout {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        spacing: Theme.s6

                        RowLayout {
                            spacing: Theme.s4

                            Item {
                                implicitWidth: 118
                                implicitHeight: 118

                                Canvas {
                                    id: taskDonutCanvas
                                    anchors.fill: parent
                                    Component.onCompleted: requestPaint()
                                    onWidthChanged: requestPaint()

                                    onPaint: {
                                        if (width <= 0 || height <= 0) return
                                        var ctx = getContext("2d")
                                        ctx.clearRect(0, 0, width, height)
                                        var agg = root.rtosAgg
                                        var tot = agg.tasks.length
                                        var cx = width / 2
                                        var cy = height / 2
                                        var r = Math.min(cx, cy) - 10
                                        if (tot <= 0) return

                                        var slices = [
                                            { cnt: agg.runningCnt, clr: Theme.hueEmerald.toString() },
                                            { cnt: agg.readyCnt,   clr: Theme.hueCyan.toString() },
                                            { cnt: agg.blockedCnt, clr: Theme.hueAmber.toString() },
                                            { cnt: agg.otherCnt,   clr: Theme.hueSlate.toString() }
                                        ]

                                        var angle = -Math.PI / 2
                                        ctx.lineWidth = 12
                                        for (var s = 0; s < slices.length; ++s) {
                                            if (slices[s].cnt <= 0) continue
                                            var span = (slices[s].cnt / tot) * Math.PI * 2
                                            ctx.strokeStyle = slices[s].clr
                                            ctx.beginPath()
                                            ctx.arc(cx, cy, r, angle, angle + span - (tot > 1 ? 0.04 : 0))
                                            ctx.stroke()
                                            angle += span
                                        }
                                    }
                                }

                                Column {
                                    anchors.centerIn: parent
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: String(root.rtosAgg.tasks.length)
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXl
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                    }
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: qsTr("Tasks")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textMuted
                                    }
                                }
                            }

                            ColumnLayout {
                                spacing: Theme.s1 + 2
                                Repeater {
                                    model: [
                                        { label: qsTr("Running"), cnt: root.rtosAgg.runningCnt, clr: Theme.hueEmerald },
                                        { label: qsTr("Ready"),   cnt: root.rtosAgg.readyCnt,   clr: Theme.hueCyan },
                                        { label: qsTr("Blocked"), cnt: root.rtosAgg.blockedCnt, clr: Theme.hueAmber },
                                        { label: qsTr("Other"),   cnt: root.rtosAgg.otherCnt,   clr: Theme.hueSlate }
                                    ]
                                    delegate: RowLayout {
                                        id: legRow
                                        required property var modelData
                                        spacing: Theme.s2
                                        Rectangle { width: 8; height: 8; radius: 4; color: legRow.modelData.clr }
                                        Text {
                                            text: legRow.modelData.label
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textSecondary
                                            Layout.preferredWidth: 64
                                        }
                                        Text {
                                            text: String(legRow.modelData.cnt)
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                        }
                                    }
                                }
                            }
                        }

                        Divider { orientation: Qt.Vertical; Layout.fillHeight: true }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s1 + 2

                            Text {
                                text: qsTr("Priority Distribution")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightMedium
                                color: Theme.textSecondary
                            }

                            Repeater {
                                model: root.rtosAgg.byPriority

                                delegate: RowLayout {
                                    id: prioRow
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Text {
                                        Layout.preferredWidth: 26
                                        text: "P" + prioRow.modelData.priority
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: prioRow.modelData.isCurrent ? Theme.weightSemiBold : Theme.weightNormal
                                        color: prioRow.modelData.isCurrent ? Theme.accent : Theme.textMuted
                                    }
                                    Text {
                                        Layout.preferredWidth: 112
                                        text: prioRow.modelData.name
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: prioRow.modelData.isCurrent ? Theme.weightSemiBold : Theme.weightNormal
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }
                                    AppProgressBar {
                                        Layout.fillWidth: true
                                        barHeight: 6
                                        from: 0; to: 10
                                        value: Math.max(1, Math.min(10, prioRow.modelData.priority + 1))
                                        fillColor: prioRow.modelData.isCurrent ? Theme.accent : Theme.hueIndigo
                                    }
                                    Text {
                                        Layout.preferredWidth: 64
                                        horizontalAlignment: Text.AlignRight
                                        text: prioRow.modelData.state
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        color: prioRow.modelData.state === "RUNNING"
                                            ? Theme.hueEmerald
                                            : (prioRow.modelData.state === "BLOCKED" ? Theme.hueAmber : Theme.textMuted)
                                    }
                                }
                            }
                        }
                    }

                    Divider { visible: root.rtosAgg.tasks.length > 0; Layout.fillWidth: true }

                    // Clean 2-column Task List Cards
                    GridLayout {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        columns: 2
                        columnSpacing: Theme.s4
                        rowSpacing: Theme.s3

                        Repeater {
                            model: root.rtosAgg.tasks

                            delegate: Rectangle {
                                id: tDetailCard
                                required property var modelData
                                readonly property color stClr: modelData.stackUsedPeakPct >= 85
                                    ? Theme.hueRose
                                    : (modelData.stackUsedPeakPct >= 70 ? Theme.hueAmber : Theme.hueEmerald)

                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                implicitHeight: tCardCol.implicitHeight + Theme.s3 * 2
                                radius: Theme.radiusLg
                                color: Theme.bgSurface
                                border.color: modelData.isCurrent ? Theme.alpha(Theme.accent, 0.55) : Theme.border
                                border.width: 1

                                ColumnLayout {
                                    id: tCardCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s3
                                    spacing: Theme.s2

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        StatusDot {
                                            size: 6
                                            color: tDetailCard.modelData.isCurrent ? Theme.hueEmerald : Theme.textMuted
                                            pulsing: tDetailCard.modelData.isCurrent
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: tDetailCard.modelData.name
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textSm
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            text: tDetailCard.modelData.state + " · P" + tDetailCard.modelData.priority
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textSecondary
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        AppProgressBar {
                                            Layout.fillWidth: true
                                            barHeight: 5
                                            from: 0; to: 100
                                            value: Math.max(0, Math.min(100, tDetailCard.modelData.stackUsedPeakPct))
                                            fillColor: tDetailCard.stClr
                                        }
                                        Text {
                                            text: tDetailCard.modelData.stackUsedPeakPct.toFixed(1) + "%"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: tDetailCard.stClr
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: "TCB " + (tDetailCard.modelData.tcbAddress || "—") + " · " + Math.round(tDetailCard.modelData.stackFreeMinBytes) + " B free / " + Math.round(tDetailCard.modelData.stackSizeBytes) + " B"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textMuted
                                            elide: Text.ElideRight
                                        }

                                        AppButton {
                                            buttonSize: "sm"
                                            variant: "ghost"
                                            iconName: Icons.sparkles
                                            text: qsTr("Analyze")
                                            onClicked: root.askAgentRequested(qsTr("Analyze FreeRTOS task '%1' (state=%2, priority=P%3, peak stack=%4%)")
                                                .arg(tDetailCard.modelData.name)
                                                .arg(tDetailCard.modelData.state)
                                                .arg(tDetailCard.modelData.priority)
                                                .arg(tDetailCard.modelData.stackUsedPeakPct.toFixed(1)))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // =============================================================
                // SUB-VIEW 3: INFORMATION FLOW ("flow")
                // =============================================================
                ColumnLayout {
                    visible: root.section === "flow"
                    Layout.fillWidth: true
                    spacing: Theme.s5

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s3

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Signal & Telemetry Flow")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXl
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("End-to-end bus topology across Agent, Safety Gate, Probe, MCU, and live RTT/UART")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                color: Theme.textSecondary
                                elide: Text.ElideRight
                            }
                        }

                        GradientButton {
                            buttonSize: "sm"
                            iconName: Icons.sparkles
                            text: qsTr("Diagnose Stream")
                            onClicked: root.askAgentRequested(qsTr("Analyze recent RTT/UART logs, interlock events, and live telemetry stream for anomalies"))
                        }
                    }

                    DataFlowDiagram {
                        Layout.fillWidth: true
                        taskCount: root.rtosAgg.tasks.length
                        watchCount: watchProxy.count
                        auditCount: auditProxy.count
                        streamLines: rttProxy.count + uartProxy.count
                        streamBytes: Number(root.rttObj.bytesReceived || 0) + Number(root.uartObj.bytesReceived || 0)
                        streamActive: !!(root.rttObj.running || root.uartObj.running)
                    }

                    // Live Watch Signals Strip (only if watched variables exist)
                    ColumnLayout {
                        visible: watchProxy.count > 0
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Live DWARF Watch Signals")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textMd
                                font.weight: Theme.weightMedium
                                color: Theme.textPrimary
                            }
                            AppButton {
                                buttonSize: "sm"
                                variant: "ghost"
                                iconName: Icons.variable
                                text: qsTr("Open Watch")
                                onClicked: root.openPluginRequested("watch")
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s3

                            Repeater {
                                model: Workbench.watchModel

                                delegate: Rectangle {
                                    id: wMini
                                    required property string expr
                                    required property string display
                                    required property string typeName
                                    required property bool changed

                                    implicitWidth: Math.max(150, wMiniCol.implicitWidth + Theme.s3 * 2)
                                    implicitHeight: wMiniCol.implicitHeight + Theme.s2 * 2
                                    radius: Theme.radiusMd
                                    color: Theme.bgSurface
                                    border.color: wMini.changed ? Theme.alpha(Theme.hueCyan, 0.55) : Theme.border
                                    border.width: 1

                                    ColumnLayout {
                                        id: wMiniCol
                                        anchors.fill: parent
                                        anchors.margins: Theme.s2
                                        spacing: 2

                                        Text {
                                            text: wMini.expr
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textSecondary
                                        }
                                        Text {
                                            text: wMini.display
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textMd
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.hueCyan
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Divider { Layout.fillWidth: true }

                    // Unified Chronological Information Stream
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Unified Telemetry Stream")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textMd
                                font.weight: Theme.weightMedium
                                color: Theme.textPrimary
                            }

                            Repeater {
                                model: [
                                    { id: "all",    label: qsTr("All"),    hue: Theme.accent },
                                    { id: "rtt",    label: "RTT",          hue: Theme.hueEmerald },
                                    { id: "uart",   label: "UART",         hue: Theme.hueSky },
                                    { id: "audit",  label: qsTr("Audit"),  hue: Theme.hueAmber },
                                    { id: "engine", label: qsTr("RPC"),    hue: Theme.hueIndigo }
                                ]

                                delegate: Chip {
                                    id: srcChip
                                    required property var modelData
                                    text: modelData.label
                                    hue: modelData.hue
                                    checkable: false
                                    active: root.flowSourceFilter === modelData.id
                                    onClicked: root.flowSourceFilter = srcChip.modelData.id
                                }
                            }
                        }

                        Text {
                            visible: root.flowFeed.length === 0
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.s4
                            Layout.bottomMargin: Theme.s4
                            horizontalAlignment: Text.AlignHCenter
                            text: qsTr("No events recorded in the selected channels yet.")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            color: Theme.textMuted
                        }

                        ColumnLayout {
                            visible: root.flowFeed.length > 0
                            Layout.fillWidth: true
                            spacing: 0

                            Repeater {
                                model: root.flowFeed

                                delegate: Item {
                                    id: evRow
                                    required property var modelData
                                    readonly property bool isErr: modelData.level === "error"
                                    readonly property bool isWarn: modelData.level === "warn"

                                    Layout.fillWidth: true
                                    implicitHeight: evContent.implicitHeight + Theme.s2 * 2

                                    Rectangle {
                                        anchors.fill: parent
                                        color: evRow.isErr
                                            ? Theme.dangerSubtle
                                            : (evRow.isWarn ? Theme.warningSubtle : "transparent")
                                    }

                                    RowLayout {
                                        id: evContent
                                        anchors.fill: parent
                                        anchors.margins: Theme.s2
                                        spacing: Theme.s3

                                        Text {
                                            Layout.preferredWidth: 50
                                            text: evRow.modelData.source
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: evRow.modelData.color
                                        }

                                        Text {
                                            Layout.preferredWidth: 78
                                            text: evRow.modelData.timeText
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textMuted
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 1

                                            Text {
                                                Layout.fillWidth: true
                                                text: evRow.modelData.headline
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textXs
                                                color: Theme.textPrimary
                                                wrapMode: Text.Wrap
                                            }
                                            Text {
                                                visible: evRow.modelData.detail.length > 0
                                                Layout.fillWidth: true
                                                text: evRow.modelData.detail
                                                font.family: Theme.fontSans
                                                font.pixelSize: Theme.textXs
                                                color: Theme.textSecondary
                                                wrapMode: Text.Wrap
                                            }
                                        }
                                    }

                                    Divider {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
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
