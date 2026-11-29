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

    // Hidden model proxies for safe reading under ComponentBehavior: Bound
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

    // Aggregated RTOS stacks & tasks summary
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

        // Priority sorted copy for ladder view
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

    // Unified chronological information flow stream
    readonly property var flowFeed: {
        var rev = root._rev
        var filt = root.flowSourceFilter
        void(rev)
        var events = []

        function collectLog(proxy, src, clr) {
            if (filt !== "all" && filt !== src) return
            var n = proxy.count
            var start = Math.max(0, n - 40)
            for (var i = start; i < n; ++i) {
                var it = proxy.itemAt(i)
                if (!it) continue
                events.push({
                    source: src.toUpperCase(),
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

        collectLog(rttProxy, "rtt", Theme.hueEmerald)
        collectLog(uartProxy, "uart", Theme.hueSky)
        collectLog(engineProxy, "engine", Theme.hueIndigo)

        if (filt === "all" || filt === "audit") {
            for (var a = 0; a < auditProxy.count; ++a) {
                var au = auditProxy.itemAt(a)
                if (!au) continue
                var ok = !!au["allowed"]
                events.push({
                    source: "AUDIT",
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
            implicitHeight: mainCol.implicitHeight + Theme.s6 * 2

            ColumnLayout {
                id: mainCol
                anchors.top: parent.top
                anchors.topMargin: Theme.s5
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width - Theme.s6 * 2, 1020)
                spacing: Theme.s4

                // =============================================================
                // SUB-VIEW 1: STACKS VISUALIZATION ("stacks")
                // =============================================================
                ColumnLayout {
                    visible: root.section === "stacks"
                    Layout.fillWidth: true
                    spacing: Theme.s4

                    // Header Card + Quick AI Diagnosis Trigger
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: stackHdrRow.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.border
                        border.width: 1

                        RowLayout {
                            id: stackHdrRow
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            IconChip { icon: Icons.gauge; hue: Theme.accent; size: 38; iconSize: 18 }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2

                                Text {
                                    text: "TELEMETRY // STACK & MEMORY MAP"
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    font.weight: Theme.weightBold
                                    color: Theme.accent
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("Task Stack High-Watermark & Headroom Visualization")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textLg
                                    font.weight: Theme.weightSemiBold
                                    color: Theme.textPrimary
                                    elide: Text.ElideRight
                                }
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "secondary"
                                iconName: Icons.cpu
                                text: qsTr("Open RTOS Panel")
                                onClicked: root.openPluginRequested("rtos")
                            }

                            GradientButton {
                                buttonSize: "sm"
                                iconName: Icons.sparkles
                                text: qsTr("Analyze Stack Risk")
                                onClicked: root.askAgentRequested(qsTr("Inspect RTOS task stack watermarks and identify overflow risks"))
                            }
                        }
                    }

                    EmptyState {
                        visible: root.rtosAgg.tasks.length === 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 280
                        iconName: Icons.gauge
                        title: qsTr("No Active RTOS Stack Telemetry")
                        description: qsTr("Connect the debug probe to a target with ELF symbols and FreeRTOS/ThreadX/Zephyr tasks to visualize live stack usage.")
                        actionText: qsTr("Open Probe & Target")
                        actionIcon: Icons.plugZap
                        onActionTriggered: root.openPluginRequested("probe")
                    }

                    // Dual Gauges + Byte Budget KPIs
                    Rectangle {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        implicitHeight: stackTopRow.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        RowLayout {
                            id: stackTopRow
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s5

                            OrbitalGauge {
                                size: 112
                                value: root.rtosAgg.peakPct
                                accentColor: root.rtosAgg.peakPct >= 85
                                    ? Theme.hueRose
                                    : (root.rtosAgg.peakPct >= 70 ? Theme.hueAmber : Theme.hueEmerald)
                                valueText: root.rtosAgg.peakPct.toFixed(1) + "%"
                                subText: "PEAK"
                                label: root.rtosAgg.peakName.length > 0 ? root.rtosAgg.peakName : qsTr("Peak Task")
                            }

                            OrbitalGauge {
                                size: 112
                                value: root.rtosAgg.aggPct
                                accentColor: Theme.hueCyan
                                valueText: root.rtosAgg.aggPct.toFixed(1) + "%"
                                subText: "POOL"
                                label: qsTr("Total Stack Pool")
                            }

                            GridLayout {
                                Layout.fillWidth: true
                                columns: 2
                                columnSpacing: Theme.s3
                                rowSpacing: Theme.s3

                                Repeater {
                                    model: [
                                        { title: qsTr("ALLOCATED STACK POOL"), val: Math.round(root.rtosAgg.totalSize) + " B", sub: qsTr("Across %1 tasks").arg(root.rtosAgg.tasks.length), hue: Theme.hueIndigo },
                                        { title: qsTr("PEAK CONSUMED"), val: Math.round(root.rtosAgg.totalUsed) + " B", sub: qsTr("High-watermark sum"), hue: Theme.accent },
                                        { title: qsTr("MIN TASK HEADROOM"), val: Math.round(root.rtosAgg.minFree) + " B", sub: root.rtosAgg.peakName, hue: root.rtosAgg.peakPct >= 85 ? Theme.hueRose : Theme.hueEmerald },
                                        { title: qsTr("TOTAL FREE RESERVE"), val: Math.round(root.rtosAgg.totalFree) + " B", sub: qsTr("Remaining RAM headroom"), hue: Theme.hueCyan }
                                    ]

                                    delegate: Rectangle {
                                        id: kpiCard
                                        required property var modelData
                                        Layout.fillWidth: true
                                        Layout.preferredWidth: 1
                                        implicitHeight: kpiCol.implicitHeight + Theme.s3 * 2
                                        radius: Theme.radiusLg
                                        color: Theme.bgElevated
                                        border.color: Theme.borderSubtle
                                        border.width: 1

                                        ColumnLayout {
                                            id: kpiCol
                                            anchors.fill: parent
                                            anchors.margins: Theme.s3
                                            spacing: 3

                                            Text {
                                                text: kpiCard.modelData.title
                                                font.family: Theme.fontMono
                                                font.pixelSize: 10
                                                font.weight: Theme.weightBold
                                                color: Theme.textMuted
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                text: kpiCard.modelData.val
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textLg
                                                font.weight: Theme.weightBold
                                                color: kpiCard.modelData.hue
                                            }
                                            Text {
                                                text: kpiCard.modelData.sub
                                                font.family: Theme.fontSans
                                                font.pixelSize: Theme.textXs
                                                color: Theme.textSecondary
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Proportional Stack Memory Block Map (Canvas)
                    Rectangle {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        implicitHeight: memMapCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: memMapCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("STACK MEMORY ALLOCATION MAP (PROPORTIONAL TO BYTES)")
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    font.weight: Theme.weightBold
                                    color: Theme.textSecondary
                                }
                                Text {
                                    text: qsTr("Dark fill = Peak Used · Light = Free Headroom")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textMuted
                                }
                            }

                            Canvas {
                                id: stackMapCanvas
                                Layout.fillWidth: true
                                Layout.preferredHeight: 62
                                Component.onCompleted: requestPaint()
                                onWidthChanged: requestPaint()

                                onPaint: {
                                    if (width <= 0 || height <= 0) return
                                    var ctx = getContext("2d")
                                    ctx.clearRect(0, 0, width, height)
                                    var tasks = root.rtosAgg.tasks
                                    var tot = root.rtosAgg.totalSize
                                    if (!tasks || tasks.length === 0 || tot <= 0) return

                                    var gap = 4
                                    var availW = width - gap * Math.max(0, tasks.length - 1)
                                    var curX = 0
                                    var barH = 38

                                    for (var i = 0; i < tasks.length; ++i) {
                                        var t = tasks[i]
                                        var w = Math.max(24, (t.stackSizeBytes / tot) * availW)
                                        var clr = t.stackUsedPeakPct >= 85
                                            ? Theme.hueRose
                                            : (t.stackUsedPeakPct >= 70 ? Theme.hueAmber : Theme.hueEmerald)

                                        // Allocated track background
                                        ctx.fillStyle = Theme.alpha(clr, Theme.isDark ? 0.14 : 0.12).toString()
                                        ctx.strokeStyle = Theme.alpha(clr, 0.65).toString()
                                        ctx.lineWidth = 1
                                        ctx.fillRect(curX, 0, w, barH)
                                        ctx.strokeRect(curX + 0.5, 0.5, w - 1, barH - 1)

                                        // Used peak watermark fill
                                        var usedW = Math.max(2, (w - 2) * (Math.min(100, t.stackUsedPeakPct) / 100.0))
                                        ctx.fillStyle = clr.toString()
                                        ctx.fillRect(curX + 1, 1, usedW, barH - 2)

                                        // Label below
                                        ctx.fillStyle = Theme.textSecondary.toString()
                                        ctx.font = "600 10px monospace"
                                        var lbl = t.name.length > 10 && w < 90 ? t.name.slice(0, 8) + "…" : t.name
                                        ctx.fillText(lbl, curX + 2, barH + 16)

                                        curX += w + gap
                                    }
                                }
                            }

                            Divider { Layout.fillWidth: true }

                            TelemetryBarChart {
                                Layout.fillWidth: true
                                title: qsTr("PER-TASK STACK UTILIZATION VS SAFETY THRESHOLDS")
                                items: root.rtosAgg.barItems
                                warnThreshold: 70
                                dangerThreshold: 85
                            }
                        }
                    }

                    // Hazard Banners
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
                            radius: Theme.radiusLg
                            color: Theme.alpha(hClr, Theme.isDark ? 0.12 : 0.08)
                            border.color: Theme.alpha(hClr, 0.55)
                            border.width: 1

                            RowLayout {
                                id: stkHazCol
                                anchors.fill: parent
                                anchors.margins: Theme.s3
                                spacing: Theme.s3

                                Icon { name: Icons.triangleAlert; size: 16; color: stkHazCard.hClr }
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
                    spacing: Theme.s4

                    // Kernel Overview Strip
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: kCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.border
                        border.width: 1

                        ColumnLayout {
                            id: kCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s3

                                IconChip { icon: Icons.layers; hue: Theme.hueEmerald; size: 38; iconSize: 18 }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Text {
                                        text: "TELEMETRY // RTOS KERNEL & SCHEDULER"
                                        font.family: Theme.fontMono
                                        font.pixelSize: 10
                                        font.weight: Theme.weightBold
                                        color: Theme.accent
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Task States, Priority Distribution & Execution Details")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textLg
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }
                                }

                                Pill {
                                    dot: true
                                    dotPulsing: root.rtosObj.schedulerRunning === true
                                    hue: root.rtosObj.schedulerRunning === true ? Theme.hueEmerald : Theme.hueSlate
                                    text: root.rtosObj.schedulerRunning === true
                                        ? qsTr("Scheduler Running")
                                        : qsTr("Scheduler Idle")
                                }
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Pill { icon: Icons.layers; hue: Theme.hueEmerald; text: qsTr("Kernel: %1").arg(root.rtosObj.rtos || "—") }
                                Pill { icon: Icons.timer; hue: Theme.hueCyan; text: qsTr("Tick: %1").arg(root.rtosObj.tickCount !== undefined && root.rtosObj.tickCount !== null ? root.rtosObj.tickCount : "—") }
                                Pill { icon: Icons.circleDot; hue: Theme.accent; text: qsTr("Current Task: %1").arg(root.rtosObj.currentTask || "—") }
                                Pill { icon: Icons.listChecks; hue: Theme.hueSlate; text: qsTr("Tasks: %1").arg(root.rtosAgg.tasks.length) }
                            }
                        }
                    }

                    // Donut State Breakdown + Priority Ladder
                    Rectangle {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        implicitHeight: taskChartRow.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        RowLayout {
                            id: taskChartRow
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s5

                            // Task State Donut Chart + Legend
                            RowLayout {
                                spacing: Theme.s4

                                Item {
                                    implicitWidth: 124
                                    implicitHeight: 124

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
                                            ctx.lineWidth = 14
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
                                            font.weight: Theme.weightBold
                                            color: Theme.textPrimary
                                        }
                                        Text {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: qsTr("TASKS")
                                            font.family: Theme.fontMono
                                            font.pixelSize: 9
                                            color: Theme.textMuted
                                        }
                                    }
                                }

                                ColumnLayout {
                                    spacing: Theme.s1 + 2
                                    Repeater {
                                        model: [
                                            { label: "RUNNING", cnt: root.rtosAgg.runningCnt, clr: Theme.hueEmerald },
                                            { label: "READY",   cnt: root.rtosAgg.readyCnt,   clr: Theme.hueCyan },
                                            { label: "BLOCKED", cnt: root.rtosAgg.blockedCnt, clr: Theme.hueAmber },
                                            { label: "OTHER",   cnt: root.rtosAgg.otherCnt,   clr: Theme.hueSlate }
                                        ]
                                        delegate: RowLayout {
                                            id: legRow
                                            required property var modelData
                                            spacing: Theme.s2
                                            Rectangle { width: 8; height: 8; radius: 4; color: legRow.modelData.clr }
                                            Text {
                                                text: legRow.modelData.label
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textXs
                                                color: Theme.textSecondary
                                                Layout.preferredWidth: 68
                                            }
                                            Text {
                                                text: String(legRow.modelData.cnt)
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textXs
                                                font.weight: Theme.weightBold
                                                color: Theme.textPrimary
                                            }
                                        }
                                    }
                                }
                            }

                            Divider { orientation: Qt.Vertical; Layout.fillHeight: true }

                            // Priority Distribution Ladder
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s1 + 2

                                Text {
                                    text: qsTr("PRIORITY SCHEDULING LADDER")
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    font.weight: Theme.weightBold
                                    color: Theme.textSecondary
                                }

                                Repeater {
                                    model: root.rtosAgg.byPriority

                                    delegate: RowLayout {
                                        id: prioRow
                                        required property var modelData
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Badge {
                                            text: "P" + prioRow.modelData.priority
                                            variant: prioRow.modelData.isCurrent ? "accent" : "neutral"
                                            compact: true
                                        }
                                        Text {
                                            Layout.preferredWidth: 112
                                            text: prioRow.modelData.name
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: prioRow.modelData.isCurrent ? Theme.weightBold : Theme.weightNormal
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }
                                        AppProgressBar {
                                            Layout.fillWidth: true
                                            barHeight: 7
                                            from: 0; to: 10
                                            value: Math.max(1, Math.min(10, prioRow.modelData.priority + 1))
                                            fillColor: prioRow.modelData.isCurrent ? Theme.accent : Theme.hueIndigo
                                        }
                                        Badge {
                                            text: prioRow.modelData.state
                                            variant: prioRow.modelData.state === "RUNNING" ? "success" : (prioRow.modelData.state === "BLOCKED" ? "warning" : "neutral")
                                            compact: true
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Detailed 2-Column Task Cards
                    GridLayout {
                        visible: root.rtosAgg.tasks.length > 0
                        Layout.fillWidth: true
                        columns: 2
                        columnSpacing: Theme.s3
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
                                color: modelData.isCurrent
                                    ? Theme.alpha(Theme.hueEmerald, Theme.isDark ? 0.10 : 0.06)
                                    : Theme.bgSurface
                                border.color: modelData.isCurrent
                                    ? Theme.alpha(Theme.hueEmerald, 0.55)
                                    : Theme.borderSubtle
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
                                            size: 7
                                            color: tDetailCard.modelData.isCurrent ? Theme.hueEmerald : Theme.textMuted
                                            pulsing: tDetailCard.modelData.isCurrent
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: tDetailCard.modelData.name
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textMd
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }
                                        Badge {
                                            text: tDetailCard.modelData.state
                                            variant: tDetailCard.modelData.state === "RUNNING" ? "success" : (tDetailCard.modelData.state === "BLOCKED" ? "warning" : "neutral")
                                            compact: true
                                        }
                                        Badge { text: "P" + tDetailCard.modelData.priority; variant: "neutral"; compact: true }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        AppProgressBar {
                                            Layout.fillWidth: true
                                            barHeight: 7
                                            from: 0; to: 100
                                            value: Math.max(0, Math.min(100, tDetailCard.modelData.stackUsedPeakPct))
                                            fillColor: tDetailCard.stClr
                                        }
                                        Text {
                                            text: tDetailCard.modelData.stackUsedPeakPct.toFixed(1) + "%"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightBold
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
                // SUB-VIEW 3: LIVE INFORMATION FLOW ("flow")
                // =============================================================
                ColumnLayout {
                    visible: root.section === "flow"
                    Layout.fillWidth: true
                    spacing: Theme.s4

                    // Live Architecture Bus Diagram
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: flowTopCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.border
                        border.width: 1

                        ColumnLayout {
                            id: flowTopCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s3

                                IconChip { icon: Icons.activity; hue: Theme.hueCyan; size: 36; iconSize: 17 }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1
                                    Text {
                                        text: "TELEMETRY // LIVE INFORMATION FLOW"
                                        font.family: Theme.fontMono
                                        font.pixelSize: 10
                                        font.weight: Theme.weightBold
                                        color: Theme.accent
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("End-to-End Agent, Interlock, SWD Probe & RTT/UART Stream Topology")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textLg
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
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
                        }
                    }

                    // Live Watch Signals Strip (when watched variables exist)
                    Rectangle {
                        visible: watchProxy.count > 0
                        Layout.fillWidth: true
                        implicitHeight: watchStripCol.implicitHeight + Theme.s3 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: watchStripCol
                            anchors.fill: parent
                            anchors.margins: Theme.s3
                            spacing: Theme.s2

                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("LIVE DWARF SIGNALS")
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    font.weight: Theme.weightBold
                                    color: Theme.textMuted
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
                                spacing: Theme.s2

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
                                        radius: Theme.radiusMd + 1
                                        color: Theme.bgElevated
                                        border.color: changed ? Theme.alpha(Theme.hueCyan, 0.60) : Theme.borderSubtle
                                        border.width: 1

                                        ColumnLayout {
                                            id: wMiniCol
                                            anchors.fill: parent
                                            anchors.margins: Theme.s2
                                            spacing: 2

                                            Text {
                                                text: wMini.expr
                                                font.family: Theme.fontMono
                                                font.pixelSize: 10
                                                color: Theme.textSecondary
                                            }
                                            Text {
                                                text: wMini.display
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textMd
                                                font.weight: Theme.weightBold
                                                color: Theme.hueCyan
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Unified Chronological Information Stream
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: streamCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: streamCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("UNIFIED LIVE TELEMETRY TIMELINE")
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    font.weight: Theme.weightBold
                                    color: Theme.textSecondary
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
                                horizontalAlignment: Text.AlignHCenter
                                text: qsTr("No events recorded in the selected channels yet.")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                color: Theme.textMuted
                            }

                            ColumnLayout {
                                visible: root.flowFeed.length > 0
                                Layout.fillWidth: true
                                spacing: 4

                                Repeater {
                                    model: root.flowFeed

                                    delegate: Rectangle {
                                        id: evRow
                                        required property var modelData
                                        readonly property bool isErr: modelData.level === "error"
                                        readonly property bool isWarn: modelData.level === "warn"

                                        Layout.fillWidth: true
                                        implicitHeight: evContent.implicitHeight + Theme.s2 * 2
                                        radius: Theme.radiusMd
                                        color: isErr
                                            ? Theme.dangerSubtle
                                            : (isWarn ? Theme.warningSubtle : Theme.bgElevated)
                                        border.color: isErr
                                            ? Theme.alpha(Theme.danger, 0.35)
                                            : Theme.borderSubtle
                                        border.width: 1

                                        RowLayout {
                                            id: evContent
                                            anchors.fill: parent
                                            anchors.margins: Theme.s2
                                            spacing: Theme.s2

                                            Rectangle {
                                                implicitWidth: 52
                                                implicitHeight: 18
                                                radius: Theme.radiusSm
                                                color: Theme.alpha(evRow.modelData.color, 0.16)
                                                border.color: Theme.alpha(evRow.modelData.color, 0.45)
                                                border.width: 1

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: evRow.modelData.source
                                                    font.family: Theme.fontMono
                                                    font.pixelSize: 9
                                                    font.weight: Theme.weightBold
                                                    color: evRow.modelData.color
                                                }
                                            }

                                            Text {
                                                Layout.preferredWidth: 82
                                                text: evRow.modelData.timeText
                                                font.family: Theme.fontMono
                                                font.pixelSize: 10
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
