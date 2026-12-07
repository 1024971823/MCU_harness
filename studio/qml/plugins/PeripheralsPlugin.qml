pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property bool compact: width < 560
    property string activeTab: "registers" // "registers" | "doctor" | "fault"
    property string filterText: ""
    property string selectedPeripheral: ""
    property bool keepHaltedOnCrash: false
    property var expandedRegs: ({})

    signal toastRequested(string msg, string level)
    signal askAgentRequested(string prompt)

    readonly property var targetObj: Workbench.target || ({})
    readonly property var probeObj: Workbench.probe || ({})
    readonly property var periphListObj: Workbench.svdPeripherals || ({})
    readonly property var regSnapObj: Workbench.svdRegisters || ({})
    readonly property var doctorObj: Workbench.peripheralDiagnosis || ({})
    readonly property var crashObj: Workbench.crashReport || ({})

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

    function toEntries(obj) {
        var out = []
        if (!obj || typeof obj !== "object") return out
        var ks = Object.keys(obj)
        for (var i = 0; i < ks.length; ++i) {
            out.push({ key: ks[i], value: obj[ks[i]] })
        }
        return out
    }

    readonly property var allPeripherals: toList(periphListObj.peripherals)
    readonly property var filteredPeripherals: {
        var q = filterText.trim().toLowerCase()
        var out = []
        for (var i = 0; i < allPeripherals.length; ++i) {
            var p = allPeripherals[i]
            var n = String(p.name || "")
            var g = String(p.group || "")
            if (q.length === 0 || n.toLowerCase().indexOf(q) >= 0 || g.toLowerCase().indexOf(q) >= 0) {
                out.push(p)
                if (out.length >= 24) break
            }
        }
        return out
    }

    readonly property string effectivePeripheral: {
        if (selectedPeripheral.length > 0) return selectedPeripheral
        if (regSnapObj.peripheral && String(regSnapObj.peripheral).length > 0) return String(regSnapObj.peripheral)
        if (allPeripherals.length > 0) return String(allPeripherals[0].name || "")
        return ""
    }

    readonly property var regRows: toList(regSnapObj.registers)
    readonly property var doctorFindings: toList(doctorObj.findings)
    readonly property var doctorIrqs: toList(doctorObj.nvic_irqs)
    readonly property var doctorPins: toList(doctorObj.configured_gpio_pins)
    readonly property var faultFlags: toList(crashObj.active_faults)
    readonly property var crashRecs: toList(crashObj.recommendations)
    readonly property var scbRows: toEntries(crashObj.scb_registers)
    readonly property var faultAddrRows: toEntries(crashObj.fault_addresses)
    readonly property var locationRows: toEntries(crashObj.locations)
    readonly property bool hasFaultData: !!(crashObj.summary && String(crashObj.summary).length > 0 && !crashObj.error)

    function isRegExpanded(name) {
        return !!expandedRegs[name]
    }

    function toggleRegExpanded(name) {
        var next = Object.assign({}, expandedRegs)
        next[name] = !next[name]
        expandedRegs = next
    }

    function selectPeripheral(name) {
        if (!name || name.length === 0) return
        selectedPeripheral = name
        if (activeTab === "doctor") {
            Workbench.runPeripheralDoctor(name)
        } else {
            Workbench.readSvdPeripheral(name)
        }
    }

    function sendDoctorToAi() {
        var p = String(doctorObj.peripheral || effectivePeripheral || "peripheral")
        var sum = String(doctorObj.summary || "")
        var lines = [qsTr("Please analyze this peripheral diagnosis report for `%1`:\nSummary: %2").arg(p).arg(sum)]
        for (var i = 0; i < doctorFindings.length; ++i) {
            var f = doctorFindings[i]
            lines.push("- [" + String(f.severity || "info").toUpperCase() + "] " + String(f.title || "") + ": " + String(f.detail || "") + " (Suggestion: " + String(f.suggestion || "") + ")")
        }
        root.askAgentRequested(lines.join("\n"))
    }

    function sendCrashToAi() {
        var sum = String(crashObj.summary || "")
        var lines = [qsTr("Please analyze this Cortex-M HardFault / crash report and pinpoint the root cause in my firmware:\nSummary: %1").arg(sum)]
        if (scbRows.length > 0) {
            var scbParts = []
            for (var i = 0; i < scbRows.length; ++i) scbParts.push(scbRows[i].key + "=" + scbRows[i].value)
            lines.push("SCB: " + scbParts.join(", "))
        }
        if (faultAddrRows.length > 0) {
            var faParts = []
            for (var j = 0; j < faultAddrRows.length; ++j) faParts.push(faultAddrRows[j].key + "=" + faultAddrRows[j].value)
            lines.push("Fault Addresses: " + faParts.join(", "))
        }
        for (var k = 0; k < faultFlags.length; ++k) {
            var fb = faultFlags[k]
            lines.push("- " + String(fb.register || "") + "." + String(fb.name || "") + ": " + String(fb.title || ""))
        }
        for (var m = 0; m < locationRows.length; ++m) {
            var loc = locationRows[m].value || ({})
            lines.push("- Location (" + locationRows[m].key + "): " + String(loc.file || "") + ":" + String(loc.line || "") + " in " + String(loc.function || ""))
        }
        root.askAgentRequested(lines.join("\n"))
    }

    Connections {
        target: Workbench
        function onDiagnoseFinished(action, ok, summary) {
            if (action === "crash" && ok) {
                root.activeTab = "fault"
            }
            if (!ok || action === "crash" || action === "peripheral_doctor") {
                root.toastRequested(summary, ok ? "info" : "error")
            }
        }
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

                // Header + Fault Pill
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2 + 2

                    IconChip {
                        visible: !root.compact
                        icon: Icons.microchip
                        hue: Theme.hueViolet
                        size: 32
                        iconSize: 16
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Text {
                            visible: !root.compact
                            Layout.fillWidth: true
                            text: qsTr("SVD & Fault Analyzer")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textLg
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.periphListObj.device
                                ? (String(root.periphListObj.device) + " · " + root.allPeripherals.length + qsTr(" peripherals"))
                                : (root.targetObj.svdExists ? Utils.basename(root.targetObj.svdPath) : qsTr("No CMSIS-SVD loaded"))
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textXs
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    Pill {
                        visible: !!(root.probeObj.connected && root.probeObj.faultActive)
                        hue: Theme.hueRose
                        dot: true
                        dotPulsing: true
                        clickable: true
                        text: root.probeObj.exceptionName ? String(root.probeObj.exceptionName) : qsTr("Fault")
                        compact: true
                        onClicked: {
                            root.activeTab = "fault"
                            Workbench.runCrashDiagnosis(root.keepHaltedOnCrash)
                        }
                    }
                }

                // Segmented View Switcher: SVD Registers | Doctor | HardFault
                SegmentedControl {
                    Layout.fillWidth: true
                    compact: true
                    currentValue: root.activeTab
                    items: [
                        { value: "registers", label: qsTr("SVD Registers") },
                        { value: "doctor",    label: qsTr("Doctor") },
                        { value: "fault",     label: (root.probeObj.faultActive ? "● " : "") + qsTr("HardFault") }
                    ]
                    onActivated: function(val) { root.activeTab = val }
                }

                // Peripheral Picker Bar (shared across Registers & Doctor)
                Rectangle {
                    visible: root.activeTab !== "fault"
                    Layout.fillWidth: true
                    implicitHeight: pickCol.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.borderSubtle
                    border.width: 1

                    ColumnLayout {
                        id: pickCol
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s2

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            SearchField {
                                Layout.fillWidth: true
                                placeholderText: qsTr("Filter peripherals (e.g. USART3, TIM1, GPIOA)...")
                                text: root.filterText
                                onTextEdited: root.filterText = text
                                onCleared: root.filterText = ""
                            }

                            IconButton {
                                buttonSize: 30
                                iconSize: 14
                                iconName: Icons.refresh
                                tooltipText: qsTr("Reload SVD / Re-read")
                                onClicked: {
                                    if (root.allPeripherals.length === 0) {
                                        Workbench.loadSvdPeripherals()
                                    } else if (root.activeTab === "doctor" && root.effectivePeripheral.length > 0) {
                                        Workbench.runPeripheralDoctor(root.effectivePeripheral)
                                    } else if (root.effectivePeripheral.length > 0) {
                                        Workbench.readSvdPeripheral(root.effectivePeripheral)
                                    }
                                }
                            }
                        }

                        Flow {
                            visible: root.filteredPeripherals.length > 0
                            Layout.fillWidth: true
                            spacing: 6

                            Repeater {
                                model: root.filteredPeripherals

                                delegate: Pill {
                                    id: pChip
                                    required property var modelData
                                    readonly property bool sel: String(pChip.modelData.name || "") === root.effectivePeripheral
                                    clickable: true
                                    compact: true
                                    hue: sel ? Theme.hueViolet : Theme.hueSlate
                                    subtle: !sel
                                    text: String(pChip.modelData.name || "")
                                    onClicked: root.selectPeripheral(String(pChip.modelData.name || ""))
                                }
                            }
                        }
                    }
                }

                // ================== TAB 1: SVD REGISTERS ==================
                ColumnLayout {
                    visible: root.activeTab === "registers"
                    Layout.fillWidth: true
                    spacing: Theme.s2 + 2

                    EmptyState {
                        visible: root.regRows.length === 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 190
                        iconName: Icons.microchip
                        title: root.regSnapObj.error ? qsTr("Register Read Failed") : qsTr("Select a Peripheral")
                        description: root.regSnapObj.error
                            ? String(root.regSnapObj.error)
                            : qsTr("Connect the debug probe and click a peripheral above to decode live register bitfields.")
                        actionText: root.effectivePeripheral.length > 0 ? qsTr("Read %1").arg(root.effectivePeripheral) : ""
                        actionIcon: Icons.refresh
                        onActionTriggered: Workbench.readSvdPeripheral(root.effectivePeripheral)
                    }

                    RowLayout {
                        visible: root.regRows.length > 0
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        Text {
                            Layout.fillWidth: true
                            text: String(root.regSnapObj.peripheral || "") + " @ " + String(root.regSnapObj.base_address || "")
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textSm
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                        }

                        AppButton {
                            buttonSize: "sm"
                            variant: "secondary"
                            iconName: Icons.refresh
                            loading: Workbench.svdLoading
                            enabled: !Workbench.svdLoading && root.effectivePeripheral.length > 0
                            text: qsTr("Read")
                            onClicked: Workbench.readSvdPeripheral(root.effectivePeripheral)
                        }
                    }

                    Repeater {
                        model: root.regRows

                        delegate: Rectangle {
                            id: regCard
                            required property var modelData
                            readonly property string rName: String(modelData.register || "")
                            readonly property bool changed: !!modelData.changed
                            readonly property bool expanded: root.isRegExpanded(rName)
                            readonly property var fieldList: root.toList(modelData.fields)

                            Layout.fillWidth: true
                            implicitHeight: regCol.implicitHeight + Theme.s3 * 2
                            radius: Theme.radiusLg
                            color: Theme.bgSurface
                            border.color: changed ? Theme.alpha(Theme.hueAmber, 0.55) : Theme.borderSubtle
                            border.width: 1

                            ColumnLayout {
                                id: regCol
                                anchors.fill: parent
                                anchors.margins: Theme.s3
                                spacing: Theme.s2

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    HoverHandler { id: regHdrHover; cursorShape: Qt.PointingHandCursor }
                                    TapHandler { onTapped: root.toggleRegExpanded(regCard.rName) }

                                    Icon {
                                        name: regCard.expanded ? Icons.chevronDown : Icons.chevronRight
                                        size: 13
                                        color: Theme.textMuted
                                    }

                                    Text {
                                        text: regCard.rName
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textSm
                                        font.weight: Theme.weightSemiBold
                                        color: regCard.changed ? Theme.hueAmber : Theme.textPrimary
                                    }

                                    Text {
                                        text: String(regCard.modelData.address || "")
                                        font.family: Theme.fontMono
                                        font.pixelSize: 10
                                        color: Theme.textMuted
                                        visible: !root.compact
                                    }

                                    Item { Layout.fillWidth: true }

                                    Badge {
                                        visible: regCard.changed && !!(regCard.modelData.prev_hex)
                                        variant: "warning"
                                        compact: true
                                        text: qsTr("was %1").arg(String(regCard.modelData.prev_hex || ""))
                                    }

                                    Badge {
                                        visible: !!regCard.modelData.is_reset_value
                                        variant: "neutral"
                                        compact: true
                                        text: qsTr("reset")
                                    }

                                    Text {
                                        text: String(regCard.modelData.raw_hex || "")
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textSm
                                        font.weight: Theme.weightSemiBold
                                        color: regCard.changed ? Theme.hueAmber : Theme.hueCyan
                                    }
                                }

                                // Expanded Bitfields
                                ColumnLayout {
                                    visible: regCard.expanded && regCard.fieldList.length > 0
                                    Layout.fillWidth: true
                                    spacing: 4

                                    Divider { Layout.fillWidth: true }

                                    Repeater {
                                        model: regCard.expanded ? regCard.fieldList : []

                                        delegate: Rectangle {
                                            id: fRow
                                            required property var modelData
                                            readonly property bool nonZero: Number(modelData.value || 0) !== 0
                                            Layout.fillWidth: true
                                            implicitHeight: fInner.implicitHeight + Theme.s1 * 2
                                            radius: Theme.radiusSm + 1
                                            color: nonZero ? Theme.accentSubtle : Theme.bgElevated

                                            RowLayout {
                                                id: fInner
                                                anchors.fill: parent
                                                anchors.leftMargin: Theme.s2
                                                anchors.rightMargin: Theme.s2
                                                anchors.topMargin: Theme.s1
                                                anchors.bottomMargin: Theme.s1
                                                spacing: Theme.s2

                                                Text {
                                                    text: String(fRow.modelData.bit_range || "")
                                                    font.family: Theme.fontMono
                                                    font.pixelSize: 10
                                                    color: Theme.textMuted
                                                    Layout.preferredWidth: 44
                                                }

                                                Text {
                                                    text: String(fRow.modelData.name || "")
                                                    font.family: Theme.fontMono
                                                    font.pixelSize: Theme.textXs
                                                    font.weight: Theme.weightMedium
                                                    color: fRow.nonZero ? Theme.textPrimary : Theme.textSecondary
                                                    Layout.preferredWidth: 74
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    text: String(fRow.modelData.meaning || fRow.modelData.description || "")
                                                    font.family: Theme.fontSans
                                                    font.pixelSize: Theme.textXs
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    text: String(fRow.modelData.hex_value || fRow.modelData.value || "0")
                                                    font.family: Theme.fontMono
                                                    font.pixelSize: Theme.textXs
                                                    font.weight: Theme.weightSemiBold
                                                    color: fRow.nonZero ? Theme.accent : Theme.textMuted
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ================== TAB 2: PERIPHERAL DOCTOR ==================
                ColumnLayout {
                    visible: root.activeTab === "doctor"
                    Layout.fillWidth: true
                    spacing: Theme.s3

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: docHdrCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusLg + 2
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: docHdrCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s2 + 2

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Text {
                                    Layout.fillWidth: true
                                    text: root.effectivePeripheral.length > 0
                                        ? qsTr("Causal Check: %1").arg(root.effectivePeripheral)
                                        : qsTr("Select a peripheral above")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textBase
                                    font.weight: Theme.weightSemiBold
                                    color: Theme.textPrimary
                                }

                                GradientButton {
                                    buttonSize: "sm"
                                    iconName: Icons.activity
                                    loading: Workbench.doctorLoading
                                    enabled: !Workbench.doctorLoading && root.effectivePeripheral.length > 0
                                    text: Workbench.doctorLoading ? qsTr("Checking…") : qsTr("Run Doctor")
                                    onClicked: Workbench.runPeripheralDoctor(root.effectivePeripheral)
                                }
                            }

                            Text {
                                visible: !!(root.doctorObj.summary || root.doctorObj.error)
                                Layout.fillWidth: true
                                text: root.doctorObj.error ? String(root.doctorObj.error) : String(root.doctorObj.summary || "")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                color: root.doctorObj.error ? Theme.hueRose : Theme.textSecondary
                                wrapMode: Text.WordWrap
                            }

                            Flow {
                                visible: !!(root.doctorObj.clock_gate)
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Pill {
                                    readonly property var cg: root.doctorObj.clock_gate || ({})
                                    dot: true
                                    compact: true
                                    hue: cg.enabled ? Theme.hueEmerald : Theme.hueRose
                                    text: cg.found_in_svd
                                        ? (qsTr("RCC Clock: ") + (cg.enabled ? qsTr("ON") : qsTr("OFF")))
                                        : qsTr("RCC Clock: N/A")
                                }

                                Pill {
                                    compact: true
                                    hue: Theme.hueCyan
                                    text: qsTr("NVIC IRQs: %1").arg(root.doctorIrqs.length)
                                }

                                Pill {
                                    compact: true
                                    hue: Theme.hueAmber
                                    text: qsTr("GPIO Pins: %1").arg(root.doctorPins.length)
                                }
                            }
                        }
                    }

                    Repeater {
                        model: root.doctorFindings

                        delegate: Rectangle {
                            id: fdCard
                            required property var modelData
                            readonly property string sev: String(modelData.severity || "info").toLowerCase()
                            readonly property color sevHue: (sev === "critical" || sev === "error") ? Theme.hueRose : (sev === "warning" ? Theme.hueAmber : Theme.hueCyan)

                            Layout.fillWidth: true
                            implicitHeight: fdCol.implicitHeight + Theme.s3 * 2
                            radius: Theme.radiusLg
                            color: Theme.bgSurface
                            border.color: Theme.alpha(sevHue, 0.38)
                            border.width: 1

                            ColumnLayout {
                                id: fdCol
                                anchors.fill: parent
                                anchors.margins: Theme.s3
                                spacing: Theme.s1 + 2

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Badge {
                                        variant: (fdCard.sev === "critical" || fdCard.sev === "error") ? "danger" : (fdCard.sev === "warning" ? "warning" : "info")
                                        compact: true
                                        text: fdCard.sev.toUpperCase()
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: String(fdCard.modelData.title || "")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textSm
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        wrapMode: Text.WordWrap
                                    }
                                }

                                Text {
                                    visible: !!(fdCard.modelData.detail)
                                    Layout.fillWidth: true
                                    text: String(fdCard.modelData.detail || "")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textSecondary
                                    wrapMode: Text.WordWrap
                                }

                                Text {
                                    visible: !!(fdCard.modelData.suggestion)
                                    Layout.fillWidth: true
                                    text: qsTr("Fix: ") + String(fdCard.modelData.suggestion || "")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.accent
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }

                    AppButton {
                        visible: root.doctorFindings.length > 0
                        Layout.fillWidth: true
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Icons.sparkles
                        text: qsTr("Ask AI to Troubleshoot Findings")
                        onClicked: root.sendDoctorToAi()
                    }
                }

                // ================== TAB 3: HARDFAULT / CRASH ANALYZER ==================
                ColumnLayout {
                    visible: root.activeTab === "fault"
                    Layout.fillWidth: true
                    spacing: Theme.s3

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: crashActCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusLg + 2
                        color: Theme.bgSurface
                        border.color: root.crashObj.fault_detected ? Theme.alpha(Theme.hueRose, 0.45) : Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: crashActCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s2 + 2

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                GradientButton {
                                    buttonSize: "sm"
                                    iconName: Icons.bug
                                    loading: Workbench.crashLoading
                                    enabled: !Workbench.crashLoading
                                    text: Workbench.crashLoading ? qsTr("Diagnosing…") : qsTr("Diagnose Fault")
                                    onClicked: Workbench.runCrashDiagnosis(root.keepHaltedOnCrash)
                                }

                                AppCheckBox {
                                    text: qsTr("Keep Halted")
                                    checked: root.keepHaltedOnCrash
                                    onToggled: root.keepHaltedOnCrash = checked
                                }

                                Item { Layout.fillWidth: true }

                                AppButton {
                                    visible: root.hasFaultData
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    iconName: Icons.sparkles
                                    text: qsTr("Ask AI")
                                    onClicked: root.sendCrashToAi()
                                }
                            }

                            Text {
                                visible: !!(root.crashObj.summary || root.crashObj.error)
                                Layout.fillWidth: true
                                text: root.crashObj.error ? String(root.crashObj.error) : String(root.crashObj.summary || "")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                font.weight: Theme.weightMedium
                                color: root.crashObj.fault_detected || root.crashObj.error ? Theme.hueRose : Theme.hueEmerald
                                wrapMode: Text.WordWrap
                            }
                        }
                    }

                    // Active Fault Flags
                    ColumnLayout {
                        visible: root.faultFlags.length > 0
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        Repeater {
                            model: root.faultFlags

                            delegate: Rectangle {
                                id: fbRow
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: fbCol.implicitHeight + Theme.s2 * 2
                                radius: Theme.radiusMd
                                color: Theme.dangerSubtle
                                border.color: Theme.alpha(Theme.hueRose, 0.32)
                                border.width: 1

                                ColumnLayout {
                                    id: fbCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    spacing: 2

                                    Text {
                                        text: String(fbRow.modelData.register || "") + "." + String(fbRow.modelData.name || "") + " — " + String(fbRow.modelData.title || "")
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.hueRose
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }

                                    Text {
                                        text: String(fbRow.modelData.description || "")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textPrimary
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }
                                }
                            }
                        }
                    }

                    // SCB & Fault Address Grid
                    GridLayout {
                        visible: root.scbRows.length > 0 || root.faultAddrRows.length > 0
                        Layout.fillWidth: true
                        columns: 2
                        columnSpacing: Theme.s2
                        rowSpacing: Theme.s2

                        Repeater {
                            model: root.scbRows.concat(root.faultAddrRows)

                            delegate: Rectangle {
                                id: kvTile
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: kvCol.implicitHeight + Theme.s2 * 2
                                radius: Theme.radiusMd
                                color: Theme.bgSurface
                                border.color: Theme.borderSubtle
                                border.width: 1

                                ColumnLayout {
                                    id: kvCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    spacing: 2

                                    Text {
                                        text: String(kvTile.modelData.key || "")
                                        font.family: Theme.fontMono
                                        font.pixelSize: 10
                                        color: Theme.textMuted
                                    }
                                    Text {
                                        text: String(kvTile.modelData.value || "")
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textSm
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                    }
                                }
                            }
                        }
                    }

                    // Source Locations & Recommendations
                    Rectangle {
                        visible: root.locationRows.length > 0 || root.crashRecs.length > 0
                        Layout.fillWidth: true
                        implicitHeight: locCol.implicitHeight + Theme.s3 * 2
                        radius: Theme.radiusLg
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: locCol
                            anchors.fill: parent
                            anchors.margins: Theme.s3
                            spacing: Theme.s2

                            Repeater {
                                model: root.locationRows

                                delegate: RowLayout {
                                    id: locDel
                                    required property var modelData
                                    readonly property var loc: modelData.value || ({})
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Badge {
                                        variant: "accent"
                                        compact: true
                                        text: String(locDel.modelData.key || "")
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: String(locDel.loc.file || "") + ":" + String(locDel.loc.line || "") + " (" + String(locDel.loc.function || "") + ")"
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textPrimary
                                        elide: Text.ElideMiddle
                                    }
                                }
                            }

                            Repeater {
                                model: root.crashRecs

                                delegate: Text {
                                    id: recTxt
                                    required property var modelData
                                    Layout.fillWidth: true
                                    text: "• " + String(recTxt.modelData || "")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textSecondary
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }
            }

            Item { Layout.preferredHeight: Theme.s5 }
        }
    }
}
