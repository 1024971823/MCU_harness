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
    signal openPluginRequested(string pluginId)

    readonly property var targetObj: Workbench.target || ({})
    readonly property var probeObj: Workbench.probe || ({})

    property bool statusCardExpanded: true
    property bool _deviceEdited: false
    property string customFirmwarePath: ""
    property bool flashVerify: true
    property bool flashResetRun: true
    property string selectedSerialNo: ""
    readonly property string effectiveFirmwarePath: customFirmwarePath.length > 0 ? customFirmwarePath : (targetObj.elfPath || "")
    readonly property bool isBinFirmware: effectiveFirmwarePath.toLowerCase().endsWith(".bin")
    property string selectedBackend: {
        var b = probeObj.backend || Settings.probeBackend || "jlink"
        return (b === "jlink" || b === "openocd" || b === "mock") ? b : "jlink"
    }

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

    readonly property var discoveredProbeList: toList(Workbench.discoveredProbes)

    Connections {
        target: Workbench
        function onTelemetryChanged() {
            if (!root._deviceEdited && !deviceField.inputField.activeFocus) {
                var nextDev = root.probeObj.device || root.targetObj.device || "STM32H563ZI"
                if (deviceField.text !== nextDev) {
                    deviceField.text = nextDev
                }
            }
        }
        function onProbeActionFinished(action, ok, message) {
            if (action === "connect" || action === "disconnect" || action === "flash" || !ok) {
                root.toastRequested(message, ok ? (action === "disconnect" ? "info" : "success") : "error")
            }
        }
    }

    FileDialog {
        id: flashFileDlg
        title: qsTr("Select Firmware Image")
        nameFilters: [qsTr("Firmware files (*.elf *.hex *.bin)"), qsTr("All files (*)")]
        onAccepted: {
            var p = selectedFile.toString()
            if (p.indexOf("file://") === 0) {
                p = decodeURIComponent(p.slice(7))
            }
            root.customFirmwarePath = p
        }
    }

    readonly property string probeStateLabel: {
        if (!probeObj.connected) return qsTr("Disconnected")
        return probeObj.halted ? qsTr("Halted") : qsTr("Running")
    }
    readonly property color probeStateHue: {
        if (!probeObj.connected) return Theme.hueSlate
        return probeObj.halted ? Theme.hueAmber : Theme.hueEmerald
    }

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
                spacing: Theme.s4

                // Top Header Bar (full title shown only when expanded/wide; compact panel uses PanelHeader above)
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2 + 2

                    IconChip {
                        visible: !root.compact
                        icon: Icons.cpu
                        hue: Theme.hueAmber
                        size: 32
                        iconSize: 16
                    }

                    ColumnLayout {
                        visible: !root.compact
                        Layout.fillWidth: true
                        spacing: 1

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Probe & Target")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textLg
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }

                        Text {
                            Layout.fillWidth: true
                            text: (root.targetObj.device || qsTr("No target")) + " · " + (root.probeObj.interfaceName || root.probeObj["interface"] || "SWD")
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textXs
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    Pill {
                        visible: root.compact
                        icon: Icons.cpu
                        hue: Theme.hueAmber
                        text: (root.targetObj.device || qsTr("No target")) + " · " + (root.probeObj.interfaceName || root.probeObj["interface"] || "SWD")
                        compact: true
                    }

                    Item {
                        visible: root.compact
                        Layout.fillWidth: true
                    }

                    Pill {
                        dot: true
                        dotPulsing: !!root.probeObj.connected && !root.probeObj.halted
                        hue: root.probeStateHue
                        text: root.probeStateLabel
                        compact: root.compact
                    }

                    IconButton {
                        buttonSize: 28
                        iconSize: 14
                        iconName: Icons.refresh
                        tooltipText: qsTr("Refresh Hardware Snapshot")
                        shortcutText: "F5"
                        onClicked: {
                            Workbench.refreshSnapshot()
                            root.toastRequested(qsTr("Hardware snapshot refreshed"), "info")
                        }
                    }
                }

                // Graphical Telemetry & Hardware Signal Chain Overview
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: visualRow.implicitHeight + Theme.s4 * 2
                    radius: Theme.radiusXl
                    color: Theme.bgSurface
                    border.color: root.probeObj.connected ? Theme.alpha(root.probeStateHue, 0.45) : Theme.borderSubtle
                    border.width: 1

                    RowLayout {
                        id: visualRow
                        anchors.fill: parent
                        anchors.margins: Theme.s4
                        spacing: Theme.s4

                        OrbitalGauge {
                            size: root.compact ? 88 : 104
                            value: !root.probeObj.connected ? 0 : (root.probeObj.halted ? 60 : 100)
                            accentColor: root.probeObj.connected ? root.probeStateHue : Theme.textMuted
                            valueText: !root.probeObj.connected ? "OFF" : (root.probeObj.halted ? "HALT" : "RUN")
                            subText: root.probeObj.connected ? (root.probeObj.interfaceName || root.probeObj["interface"] || "SWD") : "IDLE"
                            label: qsTr("Core Link")
                        }

                        SignalChainDiagram {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter
                            compact: root.compact
                            probeConnected: !!root.probeObj.connected
                            probeBackend: root.selectedBackend
                            probeHalted: !!root.probeObj.halted
                            deviceName: root.probeObj.device || root.targetObj.device || "STM32"
                            elfExists: !!root.targetObj.elfExists
                            svdExists: !!root.targetObj.svdExists
                            iocExists: !!root.targetObj.iocExists
                        }
                    }
                }

                // HardFault Alert Banner (visible ONLY when Fault is active)
                Rectangle {
                    visible: !!(root.probeObj.connected && root.probeObj.faultActive)
                    Layout.fillWidth: true
                    implicitHeight: faultRow.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.dangerSubtle
                    border.color: Theme.alpha(Theme.hueRose, 0.45)
                    border.width: 1

                    RowLayout {
                        id: faultRow
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        IconChip {
                            icon: Icons.bug
                            hue: Theme.hueRose
                            size: 28
                            iconSize: 15
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("MCU Fault Detected: %1")
                                    .arg(root.probeObj.exceptionName ? String(root.probeObj.exceptionName) : "HardFault")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightSemiBold
                                color: Theme.hueRose
                                elide: Text.ElideRight
                            }

                            Text {
                                Layout.fillWidth: true
                                text: qsTr("Decode CFSR/HFSR/BFAR registers and pinpoint C source line.")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                color: Theme.textSecondary
                                wrapMode: Text.WordWrap
                            }
                        }

                        GradientButton {
                            buttonSize: "sm"
                            iconName: Icons.bug
                            loading: Workbench.crashLoading
                            text: qsTr("Analyze Fault")
                            onClicked: {
                                Workbench.runCrashDiagnosis(false)
                                root.openPluginRequested("peripherals")
                            }
                        }
                    }
                }

                // Responsive 1-col (compact) or 2-col (wide) Grid
                GridLayout {
                    Layout.fillWidth: true
                    columns: root.compact ? 1 : 2
                    columnSpacing: Theme.s4
                    rowSpacing: Theme.s4

                    // Card 1: Debug Probe Control
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        Layout.alignment: Qt.AlignTop
                        implicitHeight: probeCardCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusLg + 2
                        color: Theme.bgSurface
                        border.color: Theme.alpha(Theme.hueAmber, 0.28)
                        border.width: 1

                        ColumnLayout {
                            id: probeCardCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                IconChip {
                                    icon: Icons.plugZap
                                    hue: Theme.hueAmber
                                    size: 26
                                    iconSize: 14
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Debug Probe")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textMd
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("SWD/JTAG attachment & Cortex-M core control")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s1 + 2

                                Text {
                                    text: qsTr("Probe Backend")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    font.weight: Theme.weightMedium
                                    color: Theme.textSecondary
                                }

                                SegmentedControl {
                                    Layout.fillWidth: true
                                    compact: root.compact
                                    currentValue: root.selectedBackend
                                    items: [
                                        { value: "jlink", label: "J-Link" },
                                        { value: "openocd", label: "OpenOCD" },
                                        { value: "mock", label: "Mock" }
                                    ]
                                    onActivated: function(val) {
                                        root.selectedBackend = val
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s1 + 2

                                Text {
                                    text: qsTr("Target Device")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    font.weight: Theme.weightMedium
                                    color: Theme.textSecondary
                                }

                                AppTextField {
                                    id: deviceField
                                    Layout.fillWidth: true
                                    monospace: true
                                    enabled: !root.probeObj.connected
                                    text: root.probeObj.device || root.targetObj.device || "STM32H563ZI"
                                    placeholderText: qsTr("e.g. STM32H563ZI / STM32F407VG")
                                    onTextEdited: root._deviceEdited = true
                                    onAccepted: {
                                        if (!root.probeObj.connected) {
                                            Workbench.probeConnect(root.selectedBackend, deviceField.text.trim(), root.selectedSerialNo)
                                            root.toastRequested(qsTr("Connecting via %1...").arg(root.selectedBackend), "info")
                                        }
                                    }
                                }
                            }

                            // Multi-Probe USB Discovery Strip
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s1 + 2

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("USB Debug Probes (%1)").arg(root.discoveredProbeList.length)
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        font.weight: Theme.weightMedium
                                        color: Theme.textSecondary
                                    }

                                    AppButton {
                                        buttonSize: "sm"
                                        variant: "secondary"
                                        iconName: Icons.radar
                                        text: qsTr("Scan USB")
                                        onClicked: Workbench.discoverProbes()
                                    }
                                }

                                Flow {
                                    visible: root.discoveredProbeList.length > 0
                                    Layout.fillWidth: true
                                    spacing: Theme.s1 + 2

                                    Repeater {
                                        model: root.discoveredProbeList
                                        delegate: Chip {
                                            id: usbChip
                                            required property var modelData
                                            readonly property string sn: String(modelData.serial_no || "")
                                            readonly property string be: String(modelData.backend || "jlink")
                                            text: String(modelData.product || be) + (sn.length > 0 ? (" #" + sn.slice(0, 12)) : "")
                                            active: root.selectedSerialNo === sn && root.selectedBackend === be
                                            hue: be === "jlink" ? Theme.hueAmber : Theme.hueSky
                                            onClicked: {
                                                root.selectedBackend = usbChip.be
                                                root.selectedSerialNo = usbChip.sn
                                            }
                                        }
                                    }
                                }
                            }

                            KeyValueRow {
                                label: qsTr("Interface")
                                value: root.probeObj.interfaceName || root.probeObj["interface"] || "SWD"
                                monospace: true
                            }
                            KeyValueRow {
                                label: qsTr("Serial No.")
                                value: root.probeObj.serialNo || ""
                                monospace: true
                                copyable: true
                            }

                            Rectangle {
                                visible: !!(root.probeObj.error && root.probeObj.error.length > 0)
                                Layout.fillWidth: true
                                implicitHeight: errTxt.implicitHeight + Theme.s2 * 2
                                radius: Theme.radiusMd
                                color: Theme.dangerSubtle
                                border.color: Theme.alpha(Theme.danger, 0.35)
                                border.width: 1

                                Text {
                                    id: errTxt
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    text: root.probeObj.error || ""
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.danger
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 6
                                    elide: Text.ElideRight
                                }
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                AppButton {
                                    buttonSize: "sm"
                                    variant: root.probeObj.connected ? "secondary" : "primary"
                                    iconName: root.probeObj.connected ? Icons.unplug : Icons.plug
                                    text: root.probeObj.connected ? qsTr("Disconnect") : qsTr("Connect")
                                    onClicked: {
                                        if (root.probeObj.connected) {
                                            Workbench.probeDisconnect()
                                        } else {
                                            Workbench.probeConnect(root.selectedBackend, deviceField.text.trim(), root.selectedSerialNo)
                                            root.toastRequested(qsTr("Connecting via %1...").arg(root.selectedBackend), "info")
                                        }
                                    }
                                }

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    iconName: Icons.pause
                                    text: qsTr("Halt")
                                    enabled: !!root.probeObj.connected
                                    onClicked: Workbench.probeHalt()
                                }

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    iconName: Icons.play
                                    text: qsTr("Resume")
                                    enabled: !!root.probeObj.connected
                                    onClicked: Workbench.probeResume()
                                }

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "danger"
                                    iconName: Icons.rotateCcw
                                    text: qsTr("Reset")
                                    enabled: !!root.probeObj.connected
                                    onClicked: confirmResetDlg.open()
                                }

                                AppButton {
                                    buttonSize: "sm"
                                    variant: root.probeObj.connected ? "primary" : "secondary"
                                    iconName: Icons.download
                                    text: Workbench.flashing ? qsTr("Flashing…") : qsTr("Flash")
                                    enabled: !Workbench.flashing && root.effectiveFirmwarePath.length > 0
                                    onClicked: confirmFlashDlg.open()
                                }
                            }
                        }
                    }

                    // Card 2: Target & Build Artifacts
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        Layout.alignment: Qt.AlignTop
                        implicitHeight: targetCardCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusLg + 2
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: targetCardCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                IconChip {
                                    icon: Icons.microchip
                                    hue: Theme.hueAmber
                                    size: 26
                                    iconSize: 14
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Target & Artifacts")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textMd
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Discovered MCU profile and firmware symbols")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }

                                Badge {
                                    text: root.targetObj.buildSystem || "unknown"
                                    variant: "warning"
                                    compact: true
                                }
                            }

                            KeyValueRow {
                                label: qsTr("Project Dir")
                                value: root.targetObj.projectDir || ""
                                monospace: true
                                middleElide: true
                                copyable: true
                            }
                            KeyValueRow {
                                label: qsTr("Device")
                                value: root.targetObj.device || ""
                                monospace: true
                            }
                            KeyValueRow {
                                label: qsTr("Core")
                                value: root.targetObj.core || ""
                                monospace: true
                            }

                            Divider { Layout.fillWidth: true }

                            // Artifact rows
                            Repeater {
                                model: [
                                    {
                                        ok: !!root.targetObj.elfExists,
                                        okText: qsTr("ELF OK"),
                                        missText: qsTr("ELF Missing"),
                                        missVariant: "warning",
                                        path: root.targetObj.elfPath || ""
                                    },
                                    {
                                        ok: !!root.targetObj.svdExists,
                                        okText: qsTr("SVD OK"),
                                        missText: qsTr("SVD Missing"),
                                        missVariant: "neutral",
                                        path: root.targetObj.svdPath || ""
                                    },
                                    {
                                        ok: !!root.targetObj.iocExists,
                                        okText: qsTr("IOC OK"),
                                        missText: qsTr("IOC Missing"),
                                        missVariant: "neutral",
                                        path: root.targetObj.iocPath || ""
                                    }
                                ]

                                delegate: RowLayout {
                                    id: artRow
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Badge {
                                        text: artRow.modelData.ok ? artRow.modelData.okText : artRow.modelData.missText
                                        variant: artRow.modelData.ok ? "success" : artRow.modelData.missVariant
                                        compact: true
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: artRow.modelData.path.length > 0 ? artRow.modelData.path : "—"
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        elide: Text.ElideMiddle
                                    }

                                    IconButton {
                                        visible: artRow.modelData.path.length > 0
                                        buttonSize: 22
                                        iconSize: 12
                                        iconName: Icons.copy
                                        tooltipText: qsTr("Copy path")
                                        onClicked: {
                                            Utils.copyToClipboard(artRow.modelData.path)
                                            root.toastRequested(qsTr("Copied path"), "info")
                                        }
                                    }
                                }
                            }

                            Divider { Layout.fillWidth: true }

                            // Firmware Flashing Section
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Text {
                                    text: qsTr("Firmware Flash")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textSm
                                    font.weight: Theme.weightSemiBold
                                    color: Theme.textPrimary
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    AppTextField {
                                        id: fwPathField
                                        Layout.fillWidth: true
                                        monospace: true
                                        enabled: !Workbench.flashing
                                        text: root.effectiveFirmwarePath
                                        placeholderText: qsTr("Select .elf / .hex / .bin firmware...")
                                        onTextEdited: root.customFirmwarePath = text
                                    }

                                    IconButton {
                                        buttonSize: 32
                                        iconSize: 15
                                        iconName: Icons.folderOpen
                                        enabled: !Workbench.flashing
                                        tooltipText: qsTr("Browse firmware image")
                                        onClicked: flashFileDlg.open()
                                    }
                                }

                                RowLayout {
                                    visible: root.isBinFirmware
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Text {
                                        text: qsTr("Base Addr")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                    }

                                    AppTextField {
                                        id: flashAddrField
                                        Layout.fillWidth: true
                                        monospace: true
                                        enabled: !Workbench.flashing
                                        text: "0x08000000"
                                        placeholderText: "0x08000000"
                                    }
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s3

                                    AppCheckBox {
                                        text: qsTr("Verify")
                                        checked: root.flashVerify
                                        enabled: !Workbench.flashing
                                        onToggled: root.flashVerify = checked
                                    }

                                    AppCheckBox {
                                        text: qsTr("Reset & Run")
                                        checked: root.flashResetRun
                                        enabled: !Workbench.flashing
                                        onToggled: root.flashResetRun = checked
                                    }

                                    Item { Layout.fillWidth: true }

                                    AppButton {
                                        buttonSize: "sm"
                                        variant: "secondary"
                                        iconName: Icons.hammer
                                        loading: Workbench.building
                                        enabled: !Workbench.building && !Workbench.flashing
                                            && !!((root.targetObj.projectDir || "").length > 0)
                                        text: Workbench.building ? qsTr("Building…") : qsTr("Build & Flash")
                                        onClicked: Workbench.runBuild(false, true)
                                    }

                                    GradientButton {
                                        buttonSize: "sm"
                                        iconName: Icons.download
                                        loading: Workbench.flashing
                                        enabled: !Workbench.flashing && !Workbench.building && root.effectiveFirmwarePath.length > 0
                                        text: Workbench.flashing ? qsTr("Flashing…") : qsTr("Flash Firmware")
                                        onClicked: confirmFlashDlg.open()
                                    }
                                }
                            }
                        }
                    }

                    // Card 3: Pin & Peripheral Health Overview
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.columnSpan: root.compact ? 1 : 2
                        implicitHeight: healthCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusLg + 2
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: healthCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                IconChip {
                                    icon: Icons.circuitBoard
                                    hue: Theme.hueAmber
                                    size: 26
                                    iconSize: 14
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("Pin & Peripheral Health Overview")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textMd
                                    font.weight: Theme.weightSemiBold
                                    color: Theme.textPrimary
                                    elide: Text.ElideRight
                                }
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Pill {
                                    dot: true
                                    hue: root.probeObj.connected ? Theme.hueEmerald : Theme.hueAmber
                                    icon: Icons.plugZap
                                    text: root.probeObj.connected ? qsTr("SWD Link Active") : qsTr("SWD Unattached")
                                }
                                Pill {
                                    dot: true
                                    hue: root.targetObj.elfExists ? Theme.hueEmerald : Theme.hueAmber
                                    icon: Icons.fileCode
                                    text: root.targetObj.elfExists ? qsTr("DWARF Symbols Ready") : qsTr("ELF Symbols Missing")
                                }
                                Pill {
                                    dot: true
                                    hue: root.targetObj.svdExists ? Theme.hueCyan : Theme.hueSlate
                                    icon: Icons.cpu
                                    text: root.targetObj.svdExists ? qsTr("CMSIS-SVD Decoded") : qsTr("No SVD Map")
                                }
                                Pill {
                                    dot: true
                                    hue: root.targetObj.iocExists ? Theme.hueAmber : Theme.hueSlate
                                    icon: Icons.waypoints
                                    text: root.targetObj.iocExists ? qsTr("CubeMX Pinout Loaded") : qsTr("No IOC Pinout")
                                }
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    iconName: Icons.bug
                                    text: qsTr("Fault Check")
                                    onClicked: {
                                        Workbench.runCrashDiagnosis(false)
                                        root.openPluginRequested("peripherals")
                                    }
                                }

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "ghost"
                                    iconName: Icons.microchip
                                    text: qsTr("SVD & Doctor")
                                    onClicked: root.openPluginRequested("peripherals")
                                }
                            }
                        }
                    }

                    // Card 4: Collapsible Hardware Status Card
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.columnSpan: root.compact ? 1 : 2
                        implicitHeight: statusCol.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusLg + 2
                        color: Theme.bgSurface
                        border.color: Theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: statusCol
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                IconChip {
                                    icon: Icons.scrollText
                                    hue: Theme.hueAmber
                                    size: 26
                                    iconSize: 14
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Hardware Status Card")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textMd
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Live markdown context injected into the Agent prompt")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }

                                IconButton {
                                    buttonSize: 26
                                    iconSize: 14
                                    iconName: Icons.copy
                                    tooltipText: qsTr("Copy Status Card")
                                    onClicked: {
                                        Utils.copyToClipboard(Workbench.statusCard || "")
                                        root.toastRequested(qsTr("Copied status card"), "success")
                                    }
                                }

                                IconButton {
                                    buttonSize: 26
                                    iconSize: 14
                                    iconName: root.statusCardExpanded ? Icons.chevronUp : Icons.chevronDown
                                    tooltipText: root.statusCardExpanded ? qsTr("Collapse") : qsTr("Expand")
                                    onClicked: root.statusCardExpanded = !root.statusCardExpanded
                                }
                            }

                            MarkdownText {
                                visible: root.statusCardExpanded
                                Layout.fillWidth: true
                                text: Workbench.statusCard || qsTr("_No status card available yet._")
                            }
                        }
                    }
                }
            }
        }
    }

    // Reset Confirmation Dialog
    AppDialog {
        id: confirmResetDlg
        dialogWidth: 440
        iconName: Icons.rotateCcw
        iconColor: Theme.hueAmber
        stripColor: Theme.hueAmber
        title: qsTr("Reset Target MCU?")
        subtitle: qsTr("Confirm whether to perform a soft reset or reset and halt at the vector table.")

        Text {
            Layout.fillWidth: true
            text: qsTr("Resetting the microcontroller will restart firmware execution and may interrupt active peripheral DMA or PWM outputs.")
            font.family: Theme.fontSans
            font.pixelSize: Theme.textBase
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }

        footer: [
            Item { Layout.fillWidth: true },
            AppButton {
                variant: "ghost"
                text: qsTr("Cancel")
                onClicked: confirmResetDlg.close()
            },
            AppButton {
                variant: "secondary"
                text: qsTr("Reset & Halt")
                onClicked: {
                    Workbench.probeReset(true)
                    root.toastRequested(qsTr("Target reset & halted"), "warning")
                    confirmResetDlg.close()
                }
            },
            AppButton {
                variant: "danger"
                text: qsTr("Reset & Run")
                onClicked: {
                    Workbench.probeReset(false)
                    root.toastRequested(qsTr("Target reset & running"), "info")
                    confirmResetDlg.close()
                }
            }
        ]
    }

    // Firmware Flash Confirmation Dialog
    AppDialog {
        id: confirmFlashDlg
        dialogWidth: 480
        iconName: Icons.download
        iconColor: Theme.accent
        stripColor: Theme.accent
        title: qsTr("Flash Firmware to Target?")
        subtitle: qsTr("Program the selected image into MCU internal Flash via %1.").arg(root.selectedBackend.toUpperCase())

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.s2

            KeyValueRow {
                label: qsTr("Target Device")
                value: deviceField.text.trim() || root.targetObj.device || "STM32"
                monospace: true
            }
            KeyValueRow {
                label: qsTr("Firmware")
                value: root.effectiveFirmwarePath
                monospace: true
                middleElide: true
            }
            KeyValueRow {
                visible: root.isBinFirmware
                label: qsTr("Load Address")
                value: flashAddrField.text.trim() || "0x08000000"
                monospace: true
            }
            KeyValueRow {
                label: qsTr("Options")
                value: (root.flashVerify ? qsTr("Verify") : qsTr("No verify")) + " · " + (root.flashResetRun ? qsTr("Reset & Run") : qsTr("Stay halted"))
            }
        }

        footer: [
            Item { Layout.fillWidth: true },
            AppButton {
                variant: "ghost"
                text: qsTr("Cancel")
                onClicked: confirmFlashDlg.close()
            },
            GradientButton {
                buttonSize: "sm"
                iconName: Icons.download
                text: qsTr("Flash Now")
                onClicked: {
                    Workbench.probeFlash(
                        root.effectiveFirmwarePath,
                        root.isBinFirmware ? flashAddrField.text.trim() : "",
                        root.flashVerify,
                        root.flashResetRun,
                        root.flashResetRun,
                        root.selectedBackend,
                        deviceField.text.trim()
                    )
                    confirmFlashDlg.close()
                }
            }
        ]
    }
}
