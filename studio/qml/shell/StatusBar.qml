pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import McuStudio
import "../components"

Rectangle {
    id: root
    implicitHeight: Theme.statusBarHeight
    color: Theme.bgSidebar

    signal openPluginRequested(string pluginId)
    signal openSettingsSection(string section)
    signal openApprovalDialog()
    signal openLicenseDialog()
    signal openUpdateDialog()
    signal openAiConnectRequested(string tab)

    readonly property var probeObj: Workbench.probe || ({})
    readonly property string modeName: Workbench.interlockMode || "interactive"
    readonly property bool needsAiSetup: Workbench.engineStatus === "ready" && !Workbench.llmConfigured

    Divider {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 1
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.s4
        anchors.rightMargin: Theme.s4
        spacing: Theme.s2 + 2

        // Engine status dot + quiet text
        RowLayout {
            spacing: 6

            StatusDot {
                size: 6
                color: {
                    if (Workbench.engineStatus === "ready") return Theme.hueEmerald
                    if (Workbench.engineStatus === "error") return Theme.hueRose
                    return Theme.hueAmber
                }
                pulsing: Workbench.turnRunning || Workbench.engineStatus === "starting"
            }

            Text {
                text: {
                    if (Workbench.turnRunning) return qsTr("Running")
                    if (Workbench.engineStatus === "ready") return qsTr("Ready")
                    if (Workbench.engineStatus === "error") return qsTr("Offline")
                    return qsTr("Starting")
                }
                font.family: Theme.fontSans
                font.pixelSize: Theme.textXs
                color: Theme.textMuted
            }
        }

        Text { text: "·"; font.pixelSize: Theme.textXs; color: Theme.textMuted }

        // Model / Setup text link
        Text {
            text: root.needsAiSetup
                ? qsTr("AI Not Connected")
                : (Workbench.model || Settings.model || "default")
            font.family: Theme.fontSans
            font.pixelSize: Theme.textXs
            color: root.needsAiSetup ? Theme.accent : (modelHover.hovered ? Theme.textPrimary : Theme.textMuted)

            HoverHandler { id: modelHover; cursorShape: Qt.PointingHandCursor }
            TapHandler {
                onTapped: root.needsAiSetup ? root.openAiConnectRequested("api") : root.openSettingsSection("model")
            }
        }

        Text { text: "·"; font.pixelSize: Theme.textXs; color: Theme.textMuted }

        // Probe status text link
        Text {
            text: {
                if (!root.probeObj.connected) return qsTr("Probe Disconnected")
                var dev = root.probeObj.device || "Target"
                var st = root.probeObj.halted ? qsTr("Halted") : qsTr("Live")
                return dev + " (" + st + ")"
            }
            font.family: Theme.fontSans
            font.pixelSize: Theme.textXs
            color: probeHover.hovered ? Theme.textPrimary : Theme.textMuted

            HoverHandler { id: probeHover; cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: root.openPluginRequested("probe") }
        }

        // Fault Alert Badge ONLY when connected MCU has active Fault
        Pill {
            visible: !!(root.probeObj.connected && root.probeObj.faultActive)
            compact: true
            hue: Theme.hueRose
            dot: true
            dotPulsing: true
            clickable: true
            text: root.probeObj.exceptionName ? String(root.probeObj.exceptionName) : qsTr("HardFault")
            tooltipText: qsTr("MCU Fault active — click to diagnose crash")
            onClicked: {
                Workbench.runCrashDiagnosis(false)
                root.openPluginRequested("peripherals")
            }
        }

        Text { text: "·"; font.pixelSize: Theme.textXs; color: Theme.textMuted }

        // Interlock mode text link
        Text {
            text: {
                if (root.modeName === "auto_safe") return qsTr("Auto-Safe")
                if (root.modeName === "read_only") return qsTr("Read-Only")
                return qsTr("Interactive")
            }
            font.family: Theme.fontSans
            font.pixelSize: Theme.textXs
            color: lockHover.hovered ? Theme.textPrimary : Theme.textMuted

            HoverHandler { id: lockHover; cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: root.openSettingsSection("safety") }
        }

        Item { Layout.fillWidth: true }

        // Pending Approvals indicator ONLY when > 0
        Text {
            visible: (Workbench.pendingApprovalsCount || 0) > 0
            text: qsTr("%1 Approval Pending").arg(Workbench.pendingApprovalsCount || 0)
            font.family: Theme.fontSans
            font.pixelSize: Theme.textXs
            font.weight: Theme.weightSemiBold
            color: Theme.hueAmber

            HoverHandler { cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: root.openApprovalDialog() }
        }

        // Tokens counter
        Text {
            visible: (Workbench.tokenUsageText || "").length > 0
            text: Workbench.tokenUsageText || ""
            font.family: Theme.fontMono
            font.pixelSize: Theme.textXs
            color: Theme.textMuted
        }

        // Update link ONLY when available
        Text {
            visible: Updater.updateAvailable
            text: "·  " + qsTr("Update %1").arg(Updater.latestVersion || "")
            font.family: Theme.fontSans
            font.pixelSize: Theme.textXs
            color: Theme.accent

            HoverHandler { cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: root.openUpdateDialog() }
        }

        Text { text: "·"; font.pixelSize: Theme.textXs; color: Theme.textMuted }

        Text {
            text: "v" + (AppInfo.version || "1.0.0")
            font.family: Theme.fontMono
            font.pixelSize: Theme.textXs
            color: Theme.textMuted
        }
    }
}
