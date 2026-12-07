pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property bool compact: width < 560
    property string symbolTab: "flash" // "flash" | "ram" | "layers"

    signal toastRequested(string msg, string level)
    signal askAgentRequested(string prompt)

    readonly property var targetObj: Workbench.target || ({})
    readonly property var buildObj: Workbench.lastBuild || ({})
    readonly property var fpObj: Workbench.footprint || ({})

    readonly property bool hasProject: !!((targetObj.projectDir || "").length > 0)
    readonly property bool hasBuildResult: Object.keys(buildObj).length > 0
    readonly property bool buildOk: !!buildObj.success
    readonly property bool hasFootprint: !!((fpObj.elf_path || fpObj.map_path || "").length > 0 && !fpObj.error)

    readonly property var errorList: toList(buildObj.errors)
    readonly property var warningList: toList(buildObj.warnings)
    readonly property var rawTailList: toList(buildObj.raw_tail)
    readonly property var diagRows: {
        var out = []
        for (var i = 0; i < errorList.length; ++i) {
            out.push({ isError: true, diag: errorList[i] })
        }
        for (var j = 0; j < warningList.length; ++j) {
            out.push({ isError: false, diag: warningList[j] })
        }
        return out
    }

    readonly property var mapRegions: toList(fpObj.map_regions)
    readonly property var topFlashSyms: toList(fpObj.top_flash_symbols)
    readonly property var topRamSyms: toList(fpObj.top_ram_symbols)
    readonly property var layerRows: toList(fpObj.layer_contributions)
    readonly property var bloatHints: toList(fpObj.bloat_hints)
    readonly property var memHazards: toList(fpObj.hazards)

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

    function fmtBytes(n) {
        var v = Number(n || 0)
        if (v >= 1048576) return (v / 1048576.0).toFixed(2) + " MB"
        if (v >= 2048) return (v / 1024.0).toFixed(1) + " KB"
        return Math.round(v) + " B"
    }

    function diagTitle(d) {
        if (!d) return ""
        var f = d.file ? Utils.basename(String(d.file)) : qsTr("<compiler>")
        var ln = d.line ? (":" + d.line) : ""
        return f + ln
    }

    function sendDiagToAi(d, isErr) {
        if (!d) return
        var f = d.file ? String(d.file) : "<unknown>"
        var ln = d.line ? (":" + d.line) : ""
        var flag = d.flag ? (" [" + d.flag + "]") : ""
        var snipList = toList(d.snippet)
        var snip = snipList.length > 0
            ? ("\n```\n" + snipList.join("\n") + "\n```")
            : ""
        var kind = isErr ? "error" : "warning"
        var prompt = qsTr("Please help fix this compiler %1 at `%2%3`%4:\n> %5%6")
            .arg(kind)
            .arg(f)
            .arg(ln)
            .arg(flag)
            .arg(String(d.message || ""))
            .arg(snip)
        root.askAgentRequested(prompt)
    }

    ScrollView {
        id: scroll
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true
        ScrollBar.vertical: AppScrollBar {}

        ColumnLayout {
            width: scroll.availableWidth
            spacing: Theme.s3

            Item { Layout.preferredHeight: root.compact ? Theme.s2 : Theme.s3 }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: root.compact ? Theme.s3 : Theme.s5
                Layout.rightMargin: root.compact ? Theme.s3 : Theme.s5
                spacing: Theme.s3

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2 + 2

                    IconChip {
                        visible: !root.compact
                        icon: Icons.hammer
                        hue: Theme.hueOrange
                        size: 32
                        iconSize: 16
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Text {
                            visible: !root.compact
                            Layout.fillWidth: true
                            text: qsTr("Build & Footprint")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textLg
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.hasProject
                                ? ((root.targetObj.buildSystem || "auto").toUpperCase()
                                   + (root.targetObj.elfPath ? (" · " + Utils.basename(root.targetObj.elfPath)) : ""))
                                : qsTr("Open a firmware workspace to build and inspect Flash/RAM usage")
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textXs
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    Pill {
                        visible: root.hasBuildResult
                        hue: root.buildOk ? Theme.hueEmerald : Theme.hueRose
                        dot: true
                        text: root.buildOk ? qsTr("Build OK") : qsTr("Build Failed")
                        compact: root.compact
                    }
                }

                // Card 1: Build & Flash Pipeline
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: pipeCol.implicitHeight + Theme.s4 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.borderSubtle
                    border.width: 1

                    ColumnLayout {
                        id: pipeCol
                        anchors.fill: parent
                        anchors.margins: Theme.s4
                        spacing: Theme.s3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Icon { name: Icons.zap; size: 15; color: Theme.hueOrange }
                            Text {
                                text: qsTr("Build Pipeline")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textBase
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                            }

                            Pill {
                                visible: !!(root.targetObj.elfStale || Workbench.elfUpdatedNotice)
                                hue: Theme.hueAmber
                                dot: true
                                text: qsTr("New ELF Ready")
                                compact: true
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            GradientButton {
                                buttonSize: "sm"
                                iconName: Icons.zap
                                loading: Workbench.building || Workbench.flashing
                                enabled: root.hasProject && !Workbench.building && !Workbench.flashing
                                text: (Workbench.building && Workbench.flashing)
                                    ? qsTr("Building & Flashing…")
                                    : qsTr("Build & Flash")
                                onClicked: Workbench.runBuild(false, true)
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "secondary"
                                iconName: Icons.hammer
                                loading: Workbench.building && !Workbench.flashing
                                enabled: root.hasProject && !Workbench.building
                                text: (Workbench.building && !Workbench.flashing)
                                    ? qsTr("Building…")
                                    : qsTr("Build")
                                onClicked: Workbench.runBuild(false, false)
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "ghost"
                                iconName: Icons.trash
                                enabled: root.hasProject && !Workbench.building && !Workbench.flashing
                                text: qsTr("Clean Build")
                                onClicked: Workbench.runBuild(true, false)
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "ghost"
                                iconName: Icons.refresh
                                loading: Workbench.footprintLoading
                                enabled: root.hasProject && !Workbench.footprintLoading
                                text: qsTr("Footprint")
                                onClicked: Workbench.refreshFootprint()
                            }
                        }

                        // Last Build Result Strip
                        Rectangle {
                            visible: root.hasBuildResult
                            Layout.fillWidth: true
                            implicitHeight: statusRow.implicitHeight + Theme.s2 * 2
                            radius: Theme.radiusMd
                            color: root.buildOk ? Theme.successSubtle : Theme.dangerSubtle
                            border.color: Theme.alpha(root.buildOk ? Theme.hueEmerald : Theme.hueRose, 0.28)
                            border.width: 1

                            RowLayout {
                                id: statusRow
                                anchors.fill: parent
                                anchors.margins: Theme.s2
                                spacing: Theme.s2

                                Icon {
                                    name: root.buildOk ? Icons.circleCheck : Icons.circleAlert
                                    size: 14
                                    color: root.buildOk ? Theme.hueEmerald : Theme.hueRose
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: root.buildOk
                                        ? qsTr("Succeeded in %1s · %2 warnings")
                                            .arg(Number(root.buildObj.duration_s || 0).toFixed(1))
                                            .arg(Number(root.buildObj.total_warnings || 0))
                                        : (root.buildObj.message && String(root.buildObj.message).length > 0
                                            ? String(root.buildObj.message)
                                            : qsTr("Failed in %1s · %2 errors, %3 warnings")
                                                .arg(Number(root.buildObj.duration_s || 0).toFixed(1))
                                                .arg(Number(root.buildObj.total_errors || 0))
                                                .arg(Number(root.buildObj.total_warnings || 0)))
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textPrimary
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }

                // Card 2: Flash & RAM Footprint
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: fpCol.implicitHeight + Theme.s4 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.borderSubtle
                    border.width: 1

                    ColumnLayout {
                        id: fpCol
                        anchors.fill: parent
                        anchors.margins: Theme.s4
                        spacing: Theme.s3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Icon { name: Icons.hardDrive; size: 15; color: Theme.hueCyan }
                            Text {
                                text: qsTr("Memory Footprint")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textBase
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                            }

                            Pill {
                                visible: root.hasFootprint && root.fpObj.stack_headroom_bytes !== undefined && root.fpObj.stack_headroom_bytes !== null
                                hue: Number(root.fpObj.stack_headroom_bytes || 0) < 4096 ? Theme.hueAmber : Theme.hueEmerald
                                text: qsTr("Headroom %1").arg(root.fmtBytes(root.fpObj.stack_headroom_bytes))
                                compact: true
                            }
                        }

                        EmptyState {
                            visible: !root.hasFootprint
                            Layout.fillWidth: true
                            Layout.preferredHeight: 150
                            iconName: Icons.hardDrive
                            title: root.fpObj.error ? qsTr("Footprint Unavailable") : qsTr("No ELF Footprint Analyzed")
                            description: root.fpObj.error
                                ? String(root.fpObj.error)
                                : qsTr("Build the firmware or click Footprint to inspect Flash/RAM regions and largest symbols.")
                            actionText: root.hasProject ? qsTr("Analyze Footprint") : ""
                            actionIcon: Icons.refresh
                            onActionTriggered: Workbench.refreshFootprint()
                        }

                        // Map Regions Progress Bars (when .map provides region capacity)
                        ColumnLayout {
                            visible: root.hasFootprint && root.mapRegions.length > 0
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Repeater {
                                model: root.mapRegions

                                delegate: ColumnLayout {
                                    id: regDel
                                    required property var modelData
                                    readonly property real pct: Math.max(0, Math.min(100, Number(modelData.percent || 0)))
                                    readonly property color barHue: pct >= 90 ? Theme.hueRose : (pct >= 75 ? Theme.hueAmber : Theme.accent)
                                    Layout.fillWidth: true
                                    spacing: 4

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Text {
                                            text: String(regDel.modelData.name || "")
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                        }
                                        Item { Layout.fillWidth: true }
                                        Text {
                                            text: root.fmtBytes(regDel.modelData.used_bytes)
                                                + " / " + root.fmtBytes(regDel.modelData.length)
                                                + " (" + regDel.pct.toFixed(1) + "%)"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textSecondary
                                        }
                                    }

                                    AppProgressBar {
                                        Layout.fillWidth: true
                                        from: 0
                                        to: 100
                                        value: regDel.pct
                                        fillColor: regDel.barHue
                                        barHeight: 7
                                    }
                                }
                            }
                        }

                        // Section Breakdown Pills (.text / .rodata / .data / .bss)
                        GridLayout {
                            visible: root.hasFootprint
                            Layout.fillWidth: true
                            columns: root.compact ? 2 : 4
                            columnSpacing: Theme.s2
                            rowSpacing: Theme.s2

                            Repeater {
                                model: root.hasFootprint ? [
                                    { label: "FLASH", val: root.fmtBytes(root.fpObj.flash_bytes), hue: Theme.hueAmber },
                                    { label: "RAM",   val: root.fmtBytes(root.fpObj.ram_bytes),   hue: Theme.hueCyan },
                                    { label: ".text", val: root.fmtBytes(root.fpObj.text_bytes),  hue: Theme.textSecondary },
                                    { label: ".bss",  val: root.fmtBytes(root.fpObj.bss_bytes),   hue: Theme.textSecondary }
                                ] : []

                                delegate: Rectangle {
                                    id: secTile
                                    required property var modelData
                                    Layout.fillWidth: true
                                    implicitHeight: secCol.implicitHeight + Theme.s2 * 2
                                    radius: Theme.radiusMd
                                    color: Theme.bgElevated
                                    border.color: Theme.borderSubtle
                                    border.width: 1

                                    ColumnLayout {
                                        id: secCol
                                        anchors.fill: parent
                                        anchors.margins: Theme.s2
                                        spacing: 2

                                        Text {
                                            text: String(secTile.modelData.label)
                                            font.family: Theme.fontMono
                                            font.pixelSize: 10
                                            color: Theme.textMuted
                                        }
                                        Text {
                                            text: String(secTile.modelData.val)
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textSm
                                            font.weight: Theme.weightSemiBold
                                            color: secTile.modelData.hue
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }
                        }

                        // Top Symbols / Layer Attribution Tabs
                        SegmentedControl {
                            visible: root.hasFootprint
                            Layout.fillWidth: true
                            compact: true
                            currentValue: root.symbolTab
                            items: [
                                { value: "flash",  label: qsTr("Top Flash") },
                                { value: "ram",    label: qsTr("Top RAM") },
                                { value: "layers", label: qsTr("Layers") }
                            ]
                            onActivated: function(val) { root.symbolTab = val }
                        }

                        // Top Symbols List
                        ColumnLayout {
                            visible: root.hasFootprint && (root.symbolTab === "flash" || root.symbolTab === "ram")
                            Layout.fillWidth: true
                            spacing: 4

                            Repeater {
                                model: root.symbolTab === "flash" ? root.topFlashSyms : root.topRamSyms

                                delegate: Rectangle {
                                    id: symRow
                                    required property var modelData
                                    Layout.fillWidth: true
                                    implicitHeight: symInner.implicitHeight + Theme.s1 * 2 + 2
                                    radius: Theme.radiusSm + 2
                                    color: Theme.bgElevated

                                    RowLayout {
                                        id: symInner
                                        anchors.fill: parent
                                        anchors.leftMargin: Theme.s2
                                        anchors.rightMargin: Theme.s2
                                        anchors.topMargin: Theme.s1 + 1
                                        anchors.bottomMargin: Theme.s1 + 1
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: String(symRow.modelData.name || "")
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textPrimary
                                            elide: Text.ElideMiddle
                                        }

                                        Badge {
                                            visible: !!(symRow.modelData.section && String(symRow.modelData.section).length > 0)
                                            text: String(symRow.modelData.section || "")
                                            variant: "neutral"
                                            compact: true
                                        }

                                        Text {
                                            text: root.fmtBytes(symRow.modelData.size)
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: root.symbolTab === "flash" ? Theme.hueOrange : Theme.hueCyan
                                        }
                                    }
                                }
                            }
                        }

                        // Layer Attribution List
                        ColumnLayout {
                            visible: root.hasFootprint && root.symbolTab === "layers"
                            Layout.fillWidth: true
                            spacing: 4

                            Text {
                                visible: root.layerRows.length === 0
                                Layout.fillWidth: true
                                text: qsTr("Generate a GNU ld .map file during link to inspect per-layer Flash/RAM contributions.")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                color: Theme.textMuted
                                wrapMode: Text.WordWrap
                            }

                            Repeater {
                                model: root.layerRows

                                delegate: Rectangle {
                                    id: layerRow
                                    required property var modelData
                                    Layout.fillWidth: true
                                    implicitHeight: layerInner.implicitHeight + Theme.s1 * 2 + 2
                                    radius: Theme.radiusSm + 2
                                    color: Theme.bgElevated

                                    RowLayout {
                                        id: layerInner
                                        anchors.fill: parent
                                        anchors.leftMargin: Theme.s2
                                        anchors.rightMargin: Theme.s2
                                        anchors.topMargin: Theme.s1 + 1
                                        anchors.bottomMargin: Theme.s1 + 1
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: String(layerRow.modelData.layer || "")
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightMedium
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            text: qsTr("F %1 (%2%)")
                                                .arg(root.fmtBytes(layerRow.modelData.flash_bytes))
                                                .arg(Number(layerRow.modelData.flash_percent || 0).toFixed(1))
                                            font.family: Theme.fontMono
                                            font.pixelSize: 10
                                            color: Theme.hueOrange
                                        }

                                        Text {
                                            text: qsTr("R %1")
                                                .arg(root.fmtBytes(layerRow.modelData.ram_bytes))
                                            font.family: Theme.fontMono
                                            font.pixelSize: 10
                                            color: Theme.hueCyan
                                        }
                                    }
                                }
                            }
                        }

                        // Bloat Hints & Memory Hazards
                        ColumnLayout {
                            visible: root.hasFootprint && (root.bloatHints.length > 0 || root.memHazards.length > 0)
                            Layout.fillWidth: true
                            spacing: 4

                            Divider { Layout.fillWidth: true }

                            Repeater {
                                model: root.bloatHints

                                delegate: RowLayout {
                                    id: bloatDel
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Icon { name: Icons.triangleAlert; size: 12; color: Theme.hueAmber }
                                    Text {
                                        Layout.fillWidth: true
                                        text: String(bloatDel.modelData.message || "")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }

                            Repeater {
                                model: root.memHazards

                                delegate: RowLayout {
                                    id: hazDel
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Icon { name: Icons.shieldAlert; size: 12; color: Theme.hueRose }
                                    Text {
                                        Layout.fillWidth: true
                                        text: String(hazDel.modelData.message || "")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.hueRose
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }
                        }
                    }
                }

                // Card 3: Compiler Diagnostics (Errors & Warnings + Ask AI to Fix)
                Rectangle {
                    visible: root.diagRows.length > 0 || root.rawTailList.length > 0
                    Layout.fillWidth: true
                    implicitHeight: diagCol.implicitHeight + Theme.s4 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.borderSubtle
                    border.width: 1

                    ColumnLayout {
                        id: diagCol
                        anchors.fill: parent
                        anchors.margins: Theme.s4
                        spacing: Theme.s2 + 2

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Icon {
                                name: root.errorList.length > 0 ? Icons.circleAlert : Icons.triangleAlert
                                size: 15
                                color: root.errorList.length > 0 ? Theme.hueRose : Theme.hueAmber
                            }
                            Text {
                                text: qsTr("Compiler Diagnostics")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textBase
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                            }
                            Badge {
                                visible: root.errorList.length > 0
                                variant: "danger"
                                compact: true
                                text: qsTr("%1 errors").arg(Number(root.buildObj.total_errors || root.errorList.length))
                            }
                            Badge {
                                visible: root.warningList.length > 0
                                variant: "warning"
                                compact: true
                                text: qsTr("%1 warns").arg(Number(root.buildObj.total_warnings || root.warningList.length))
                            }
                        }

                        Repeater {
                            model: root.diagRows

                            delegate: Rectangle {
                                id: dRow
                                required property var modelData
                                readonly property bool isErr: !!modelData.isError
                                readonly property var diag: modelData.diag || ({})
                                Layout.fillWidth: true
                                implicitHeight: dCol.implicitHeight + Theme.s2 * 2
                                radius: Theme.radiusMd
                                color: isErr ? Theme.dangerSubtle : Theme.bgElevated
                                border.color: isErr ? Theme.alpha(Theme.hueRose, 0.30) : Theme.borderSubtle
                                border.width: 1

                                ColumnLayout {
                                    id: dCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    spacing: 4

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: root.diagTitle(dRow.diag)
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: dRow.isErr ? Theme.hueRose : Theme.hueAmber
                                            elide: Text.ElideMiddle
                                        }

                                        AppButton {
                                            buttonSize: "sm"
                                            variant: "ghost"
                                            iconName: Icons.sparkles
                                            text: qsTr("Fix with AI")
                                            onClicked: root.sendDiagToAi(dRow.diag, dRow.isErr)
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: String(dRow.diag.message || "")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textPrimary
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }
                        }

                        // Raw tail fallback if no structured diagnostic matched
                        Rectangle {
                            visible: root.diagRows.length === 0 && root.rawTailList.length > 0
                            Layout.fillWidth: true
                            implicitHeight: rawText.implicitHeight + Theme.s2 * 2
                            radius: Theme.radiusMd
                            color: Theme.bgElevated
                            border.color: Theme.borderSubtle
                            border.width: 1

                            Text {
                                id: rawText
                                anchors.fill: parent
                                anchors.margins: Theme.s2
                                text: root.rawTailList.join("\n")
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textXs
                                color: Theme.textSecondary
                                wrapMode: Text.WrapAnywhere
                            }
                        }
                    }
                }
            }

            Item { Layout.preferredHeight: Theme.s5 }
        }
    }
}
