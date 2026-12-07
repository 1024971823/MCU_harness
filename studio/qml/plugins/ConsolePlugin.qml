pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property bool compact: width < 560
    signal toastRequested(string msg, string level)
    signal askAgentRequested(string prompt)

    property string activeTab: "rtt"       // "rtt" | "uart"
    property string viewMode: "ascii"      // "ascii" | "hex" | "split"
    property string levelFilter: "all"     // "all" | "warn" | "error"
    property string filterText: ""
    property bool autoScroll: true
    property bool showTimestamps: true
    property bool showMacros: true
    property bool txHexMode: false
    property bool txAppendCrlf: true
    property var txHistory: []
    property int txHistoryIdx: -1

    property bool newMacroHex: false
    property bool newMacroCrlf: true

    readonly property var rttObj: Workbench.rtt || ({})
    readonly property var uartObj: Workbench.uart || ({})
    readonly property var activeLogModel: activeTab === "rtt" ? Workbench.rttLogModel : Workbench.uartLogModel
    readonly property var baudList: ["9600", "19200", "38400", "57600", "115200", "230400", "460800", "921600"]

    readonly property var macroList: {
        var raw = Settings.consoleMacros
        if (!raw) return []
        if (Array.isArray(raw)) return raw
        if (typeof raw === "object" && raw.length !== undefined) {
            var out = []
            for (var i = 0; i < raw.length; ++i) out.push(raw[i])
            return out
        }
        return []
    }

    function sendPayload(payload, hexMode, appendCrlf, recordHistory) {
        var cmd = String(payload || "").trim()
        if (cmd.length === 0) return
        if (recordHistory) {
            var h = root.txHistory.slice(0)
            if (h.length === 0 || h[h.length - 1] !== cmd) {
                h.push(cmd)
                if (h.length > 50) h.shift()
                root.txHistory = h
            }
            root.txHistoryIdx = -1
        }
        if (root.activeTab === "rtt") {
            Workbench.rttWrite(cmd, !!hexMode, !!appendCrlf)
        } else {
            Workbench.uartWrite(cmd, !!hexMode, !!appendCrlf)
        }
    }

    function sendRecentLogsToAi() {
        var txt = activeLogModel ? activeLogModel.recentLinesText(50) : ""
        if (!txt || txt.trim().length === 0) {
            root.toastRequested(qsTr("No buffered logs to send to AI"), "info")
            return
        }
        var ch = root.activeTab === "rtt" ? "RTT" : "UART"
        var prompt = qsTr("Please analyze the recent %1 console logs below and highlight any anomalies or root causes:\n```text\n%2\n```")
            .arg(ch)
            .arg(txt)
        root.askAgentRequested(prompt)
    }

    Connections {
        target: Workbench
        function onProbeActionFinished(action, ok, message) {
            if ((action === "rtt_write" || action === "uart_write") && !ok) {
                root.toastRequested(message, "error")
            }
        }
    }

    FileDialog {
        id: exportLogDlg
        title: qsTr("Export Console Logs")
        fileMode: FileDialog.SaveFile
        nameFilters: [qsTr("Log files (*.log *.txt)"), qsTr("All files (*)")]
        defaultSuffix: "log"
        onAccepted: {
            var ok = root.activeLogModel && root.activeLogModel.exportToFile(selectedFile, root.viewMode === "hex")
            root.toastRequested(
                ok ? qsTr("Exported logs to %1").arg(Utils.basename(selectedFile))
                   : qsTr("Failed to export logs (buffer empty)"),
                ok ? "success" : "error"
            )
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: root.compact ? Theme.s3 : Theme.s5
        spacing: Theme.s3

        // Header + RTT/UART Tab Switcher
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s1 + 2

            IconChip {
                visible: !root.compact
                icon: Icons.squareTerminal
                hue: Theme.hueSky
                size: 30
                iconSize: 15
            }

            TabBarLine {
                id: tabBar
                Layout.fillWidth: true
                clip: true
                currentId: root.activeTab
                tabs: [
                    { id: "rtt", label: qsTr("RTT"), icon: Icons.activity, badge: root.rttObj.running ? qsTr("LIVE") : "" },
                    { id: "uart", label: qsTr("UART"), icon: Icons.terminal, badge: root.uartObj.running ? qsTr("LIVE") : "" }
                ]
                onTabSelected: function(tabId) {
                    root.activeTab = tabId
                }
            }

            IconButton {
                visible: !root.compact
                buttonSize: 28
                iconSize: 14
                iconName: Icons.sparkles
                enabled: logList.count > 0
                tooltipText: qsTr("Send recent 50 log lines to AI")
                onClicked: root.sendRecentLogsToAi()
            }

            IconButton {
                visible: !root.compact
                buttonSize: 28
                iconSize: 14
                iconName: Icons.download
                enabled: logList.count > 0
                tooltipText: qsTr("Export logs to file")
                onClicked: exportLogDlg.open()
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.zap
                active: root.showMacros
                tooltipText: root.showMacros ? qsTr("Hide quick macros") : qsTr("Show quick macros")
                onClicked: root.showMacros = !root.showMacros
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.pin
                active: root.autoScroll
                tooltipText: qsTr("Auto-scroll")
                onClicked: root.autoScroll = !root.autoScroll
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.trash
                tooltipText: qsTr("Clear logs")
                onClicked: {
                    if (root.activeTab === "rtt") {
                        Workbench.clearRttLogs()
                        root.toastRequested(qsTr("RTT logs cleared"), "info")
                    } else {
                        Workbench.clearUartLogs()
                        root.toastRequested(qsTr("UART logs cleared"), "info")
                    }
                }
            }
        }

        // Channel Configuration & Controls Card
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: ctrlCol.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgSurface
            border.color: Theme.alpha(Theme.hueSky, 0.25)
            border.width: 1

            ColumnLayout {
                id: ctrlCol
                anchors.fill: parent
                anchors.margins: Theme.s3
                spacing: Theme.s2 + 2

                // RTT Controls
                RowLayout {
                    visible: root.activeTab === "rtt"
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("SEGGER RTT · Channel %1").arg(root.rttObj.channel || 0)
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textBase
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("%1 lines · %2")
                                .arg(root.rttObj.bufferedLines || 0)
                                .arg(Utils.formatBytes(root.rttObj.bytesReceived || 0))
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textXs
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: root.rttObj.running ? "danger" : "primary"
                        iconName: root.rttObj.running ? Icons.stop : Icons.play
                        text: root.rttObj.running ? qsTr("Stop RTT") : qsTr("Start RTT")
                        onClicked: {
                            if (root.rttObj.running) Workbench.rttStop()
                            else Workbench.rttStart(0)
                        }
                    }
                }

                // UART Controls
                GridLayout {
                    visible: root.activeTab === "uart"
                    Layout.fillWidth: true
                    columns: root.compact ? 1 : 3
                    columnSpacing: Theme.s2
                    rowSpacing: Theme.s2

                    AppTextField {
                        id: uartPortField
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        monospace: true
                        placeholderText: "/dev/ttyACM0"
                        text: root.uartObj.port || Settings.uartPort || "/dev/ttyACM0"
                    }

                    RowLayout {
                        Layout.fillWidth: root.compact
                        spacing: Theme.s2

                        AppComboBox {
                            id: uartBaudBox
                            Layout.fillWidth: root.compact
                            Layout.preferredWidth: root.compact ? 1 : 118
                            model: root.baudList
                            currentIndex: {
                                var b = String(root.uartObj.baudrate || Settings.uartBaudrate || 115200)
                                var idx = root.baudList.indexOf(b)
                                return idx >= 0 ? idx : 4
                            }
                        }

                        AppButton {
                            buttonSize: "sm"
                            variant: root.uartObj.running ? "danger" : "primary"
                            iconName: root.uartObj.running ? Icons.stop : Icons.play
                            text: root.uartObj.running ? qsTr("Stop") : qsTr("Start")
                            onClicked: {
                                if (root.uartObj.running) Workbench.uartStop()
                                else Workbench.uartStart(uartPortField.text, parseInt(uartBaudBox.currentText, 10))
                            }
                        }
                    }
                }

                SearchField {
                    Layout.fillWidth: true
                    fieldHeight: 30
                    placeholderText: root.activeTab === "rtt"
                        ? qsTr("Filter RTT log stream...")
                        : qsTr("Filter UART log stream...")
                    text: root.filterText
                    onTextEdited: root.filterText = text
                    onCleared: root.filterText = ""
                }

                // View Mode (ASCII | HEX | Split) + Level Filter + Timestamp toggle
                Flow {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    SegmentedControl {
                        compact: true
                        currentValue: root.viewMode
                        items: [
                            { value: "ascii", label: "ASCII" },
                            { value: "hex",   label: "HEX" },
                            { value: "split", label: qsTr("Split") }
                        ]
                        onActivated: function(val) { root.viewMode = val }
                    }

                    RowLayout {
                        spacing: 4

                        Repeater {
                            model: [
                                { id: "all",   label: qsTr("All"),   hue: Theme.hueSky },
                                { id: "warn",  label: qsTr("Warn"),  hue: Theme.hueAmber },
                                { id: "error", label: qsTr("Error"), hue: Theme.hueRose }
                            ]

                            delegate: Pill {
                                id: lvlPill
                                required property var modelData
                                readonly property bool sel: root.levelFilter === modelData.id
                                clickable: true
                                compact: true
                                hue: modelData.hue
                                subtle: !sel
                                text: String(modelData.label)
                                onClicked: root.levelFilter = String(lvlPill.modelData.id)
                            }
                        }

                        Pill {
                            clickable: true
                            compact: true
                            hue: Theme.hueSlate
                            subtle: !root.showTimestamps
                            text: qsTr("Time")
                            onClicked: root.showTimestamps = !root.showTimestamps
                        }

                        Pill {
                            visible: root.compact && logList.count > 0
                            clickable: true
                            compact: true
                            hue: Theme.accent
                            icon: Icons.sparkles
                            text: qsTr("Ask AI")
                            onClicked: root.sendRecentLogsToAi()
                        }

                        Pill {
                            visible: root.compact && logList.count > 0
                            clickable: true
                            compact: true
                            hue: Theme.hueCyan
                            icon: Icons.download
                            text: qsTr("Export")
                            onClicked: exportLogDlg.open()
                        }
                    }
                }
            }
        }

        // Log Stream Viewport
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: Theme.radiusLg
            color: Theme.codeBg
            border.color: Theme.borderSubtle
            border.width: 1

            EmptyState {
                visible: logList.count === 0
                anchors.fill: parent
                iconName: Icons.squareTerminal
                title: root.activeTab === "rtt" ? qsTr("No RTT Output") : qsTr("No UART Output")
                description: root.activeTab === "rtt"
                    ? qsTr("Start RTT capture to stream real-time target logs over SWD.")
                    : qsTr("Configure port & baudrate and click Start to stream serial telemetry.")
            }

            ListView {
                id: logList
                visible: count > 0
                anchors.fill: parent
                anchors.margins: Theme.s2 + 2
                clip: true
                spacing: 4
                model: root.activeLogModel
                ScrollBar.vertical: AppScrollBar {}

                onCountChanged: {
                    if (root.autoScroll && count > 0) {
                        Qt.callLater(function() {
                            if (logList.count > 0) logList.positionViewAtEnd()
                        })
                    }
                }

                delegate: Item {
                    id: logLine
                    required property string text
                    required property string timeText
                    required property string level
                    required property string rawHex

                    readonly property string normLvl: (level || "").toLowerCase()
                    readonly property string lowerText: (text || "").toLowerCase()
                    readonly property bool isErrLine: normLvl === "error"
                        || lowerText.indexOf("error") !== -1
                        || lowerText.indexOf("fault") !== -1
                        || lowerText.indexOf("assert") !== -1
                        || lowerText.indexOf("panic") !== -1
                    readonly property bool isWarnLine: !isErrLine && (normLvl === "warn" || lowerText.indexOf("warn") !== -1)

                    readonly property bool matches: {
                        if (root.levelFilter === "error" && !isErrLine) return false
                        if (root.levelFilter === "warn" && !(isErrLine || isWarnLine)) return false
                        var q = root.filterText.trim().toLowerCase()
                        if (q.length === 0) return true
                        return lowerText.indexOf(q) !== -1 || (rawHex || "").toLowerCase().indexOf(q) !== -1
                    }

                    visible: matches
                    width: logList.width
                    height: visible ? lineCol.implicitHeight + 2 : 0

                    ColumnLayout {
                        id: lineCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        spacing: 2

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Text {
                                visible: root.showTimestamps
                                Layout.alignment: Qt.AlignTop
                                text: logLine.timeText
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textXs
                                color: Theme.textMuted
                            }

                            TextEdit {
                                Layout.fillWidth: true
                                readOnly: true
                                selectByMouse: true
                                text: root.viewMode === "hex" ? (logLine.rawHex || "") : logLine.text
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textSm
                                color: {
                                    if (logLine.isErrLine) return Theme.hueRose
                                    if (logLine.isWarnLine) return Theme.hueAmber
                                    return root.viewMode === "hex" ? Theme.hueCyan : Theme.textPrimary
                                }
                                selectionColor: Theme.accentSubtle
                                selectedTextColor: Theme.textPrimary
                                wrapMode: TextEdit.WrapAnywhere
                            }
                        }

                        TextEdit {
                            visible: root.viewMode === "split" && (logLine.rawHex || "").length > 0
                            Layout.fillWidth: true
                            Layout.leftMargin: root.showTimestamps ? 74 : 0
                            readOnly: true
                            selectByMouse: true
                            text: logLine.rawHex || ""
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            color: Theme.hueCyan
                            opacity: 0.85
                            wrapMode: TextEdit.WrapAnywhere
                        }
                    }
                }
            }
        }

        // Programmable Quick TX Macros Strip
        Rectangle {
            visible: root.showMacros
            Layout.fillWidth: true
            implicitHeight: macroFlow.implicitHeight + Theme.s2 * 2
            radius: Theme.radiusLg
            color: Theme.bgSurface
            border.color: Theme.borderSubtle
            border.width: 1

            Flow {
                id: macroFlow
                anchors.fill: parent
                anchors.margins: Theme.s2
                spacing: 6

                Repeater {
                    model: root.macroList

                    delegate: Pill {
                        id: mPill
                        required property var modelData
                        readonly property bool isHex: !!(modelData && modelData.hexMode)
                        clickable: true
                        compact: true
                        hue: isHex ? Theme.hueOrange : Theme.hueSky
                        text: (isHex ? "HEX · " : "") + String(modelData.label || modelData.payload || "")
                        tooltipText: String(modelData.payload || "")
                        onClicked: root.sendPayload(modelData.payload, modelData.hexMode, modelData.appendCrlf, true)
                    }
                }

                Pill {
                    clickable: true
                    compact: true
                    hue: Theme.hueSlate
                    icon: Icons.plus
                    text: qsTr("Macro")
                    tooltipText: qsTr("Add or manage TX quick macros")
                    onClicked: macroDlg.open()
                }
            }
        }

        // Enhanced Command Input Bar (TX with ASCII/HEX toggle, CRLF & History)
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: txRow.implicitHeight + Theme.s2 * 2
            radius: Theme.radiusLg
            color: Theme.bgSurface
            border.color: Theme.borderSubtle
            border.width: 1

            RowLayout {
                id: txRow
                anchors.fill: parent
                anchors.margins: Theme.s2
                spacing: Theme.s1 + 2

                Pill {
                    clickable: true
                    compact: true
                    hue: root.txHexMode ? Theme.hueOrange : Theme.hueSky
                    subtle: false
                    text: root.txHexMode ? "HEX" : "TXT"
                    tooltipText: root.txHexMode ? qsTr("Sending HEX bytes (click for ASCII)") : qsTr("Sending ASCII text (click for HEX)")
                    onClicked: root.txHexMode = !root.txHexMode
                }

                Pill {
                    visible: !root.txHexMode
                    clickable: true
                    compact: true
                    hue: root.txAppendCrlf ? Theme.hueCyan : Theme.hueSlate
                    subtle: !root.txAppendCrlf
                    text: "\\r\\n"
                    tooltipText: qsTr("Append CRLF on send")
                    onClicked: root.txAppendCrlf = !root.txAppendCrlf
                }

                AppTextField {
                    id: txInput
                    Layout.fillWidth: true
                    monospace: true
                    placeholderText: root.txHexMode
                        ? qsTr("HEX bytes (e.g. 01 03 00 00 00 02 C4 0B)...")
                        : (root.activeTab === "rtt" ? qsTr("Send to RTT ch0 (↑↓ history)...") : qsTr("Send to UART (↑↓ history)..."))
                    onAccepted: {
                        if (text.trim().length === 0) return
                        root.sendPayload(text, root.txHexMode, root.txAppendCrlf, true)
                        text = ""
                    }

                    Keys.onUpPressed: {
                        if (root.txHistory.length === 0) return
                        if (root.txHistoryIdx < 0) root.txHistoryIdx = root.txHistory.length - 1
                        else if (root.txHistoryIdx > 0) root.txHistoryIdx -= 1
                        txInput.text = root.txHistory[root.txHistoryIdx]
                    }
                    Keys.onDownPressed: {
                        if (root.txHistory.length === 0 || root.txHistoryIdx < 0) return
                        if (root.txHistoryIdx < root.txHistory.length - 1) {
                            root.txHistoryIdx += 1
                            txInput.text = root.txHistory[root.txHistoryIdx]
                        } else {
                            root.txHistoryIdx = -1
                            txInput.text = ""
                        }
                    }
                }

                AppButton {
                    buttonSize: "sm"
                    variant: "secondary"
                    iconName: Icons.send
                    text: root.compact ? "" : qsTr("Send")
                    tooltipText: qsTr("Send")
                    onClicked: txInput.accepted()
                }
            }
        }
    }

    // Manage / Add TX Macro Dialog
    AppDialog {
        id: macroDlg
        dialogWidth: 460
        iconName: Icons.zap
        iconColor: Theme.hueSky
        stripColor: Theme.hueSky
        title: qsTr("Quick TX Macros")
        subtitle: qsTr("One-click ASCII commands or HEX protocol frames")

        AppTextField {
            id: macroLabelField
            Layout.fillWidth: true
            placeholderText: qsTr("Button label (e.g. Modbus Read)...")
        }

        AppTextField {
            id: macroPayloadField
            Layout.fillWidth: true
            monospace: true
            placeholderText: root.newMacroHex ? qsTr("01 03 00 00 00 02 C4 0B") : qsTr("status")
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3

            AppCheckBox {
                text: qsTr("HEX bytes")
                checked: root.newMacroHex
                onToggled: root.newMacroHex = checked
            }

            AppCheckBox {
                enabled: !root.newMacroHex
                text: qsTr("Append CRLF")
                checked: root.newMacroCrlf
                onToggled: root.newMacroCrlf = checked
            }

            Item { Layout.fillWidth: true }

            GradientButton {
                buttonSize: "sm"
                iconName: Icons.plus
                enabled: macroLabelField.text.trim().length > 0 && macroPayloadField.text.trim().length > 0
                text: qsTr("Save Macro")
                onClicked: {
                    Settings.addConsoleMacro(
                        macroLabelField.text,
                        macroPayloadField.text,
                        root.newMacroHex,
                        root.newMacroHex ? false : root.newMacroCrlf
                    )
                    macroLabelField.text = ""
                    macroPayloadField.text = ""
                }
            }
        }

        Divider {
            visible: root.macroList.length > 0
            Layout.fillWidth: true
        }

        ColumnLayout {
            visible: root.macroList.length > 0
            Layout.fillWidth: true
            spacing: 4

            Repeater {
                model: root.macroList

                delegate: RowLayout {
                    id: mEditRow
                    required property var modelData
                    required property int index
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    Badge {
                        variant: modelData.hexMode ? "warning" : "info"
                        compact: true
                        text: modelData.hexMode ? "HEX" : "TXT"
                    }

                    Text {
                        text: String(mEditRow.modelData.label || "")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textXs
                        font.weight: Theme.weightMedium
                        color: Theme.textPrimary
                    }

                    Text {
                        Layout.fillWidth: true
                        text: String(mEditRow.modelData.payload || "")
                        font.family: Theme.fontMono
                        font.pixelSize: Theme.textXs
                        color: Theme.textMuted
                        elide: Text.ElideRight
                    }

                    IconButton {
                        buttonSize: 22
                        iconSize: 12
                        iconName: Icons.trash
                        danger: true
                        onClicked: Settings.removeConsoleMacro(mEditRow.index)
                    }
                }
            }
        }

        footer: [
            Item { Layout.fillWidth: true },
            AppButton {
                variant: "secondary"
                text: qsTr("Done")
                onClicked: macroDlg.close()
            }
        ]
    }
}
