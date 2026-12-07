pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Rectangle {
    id: root
    property int activePage: 0
    property bool threadsVisible: true
    property bool pluginPanelVisible: false
    property string chatViewMode: "chat" // "chat" | "stacks" | "tasks" | "flow"
    property int taskCount: 0
    property int hazardCount: 0

    signal openProjectRequested()
    signal toggleThreadsRequested()
    signal togglePluginPanelRequested()
    signal openCommandPaletteRequested()
    signal openAiConnectRequested(string tab)
    signal chatViewModeSelected(string mode)

    implicitHeight: Theme.topBarHeight
    color: Theme.bgCanvas

    readonly property var targetObj: Workbench.target || ({})
    readonly property string activeProjectDir: targetObj.projectDir || Settings.projectDir || ""
    readonly property string projectName: activeProjectDir.length > 0 ? Utils.basename(activeProjectDir) : qsTr("No Workspace")
    readonly property bool needsAiSetup: Workbench.engineStatus === "ready" && !Workbench.llmConfigured

    readonly property var workspaceList: {
        var out = []
        var seen = {}
        var cur = root.activeProjectDir
        if (cur && cur.length > 0) {
            seen[cur] = true
            out.push({ path: cur, name: Utils.basename(cur), active: true })
        }
        var recents = Settings.recentProjects || []
        for (var i = 0; i < recents.length; ++i) {
            var p = String(recents[i] || "").trim()
            if (p.length > 0 && !seen[p]) {
                seen[p] = true
                out.push({ path: p, name: Utils.basename(p), active: false })
            }
        }
        return out
    }

    readonly property string pageTitle: {
        switch (root.activePage) {
        case 1: return qsTr("Skills")
        case 2: return qsTr("Hardware Tools")
        case 3: return qsTr("Archive")
        case 4: return qsTr("Settings")
        case 5: return qsTr("Telemetry")
        default: return ""
        }
    }

    Divider {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.s4
        anchors.rightMargin: Theme.s4
        spacing: Theme.s3

        // Left: Sidebar reopen toggle (when collapsed) + Quiet Workspace Switcher
        RowLayout {
            spacing: Theme.s2

            IconButton {
                visible: !root.threadsVisible
                buttonSize: 30
                iconSize: 16
                iconName: Icons.panelLeftOpen
                tooltipText: qsTr("Show Sidebar")
                shortcutText: "Ctrl+B"
                onClicked: root.toggleThreadsRequested()
            }

            Rectangle {
                id: projectBtn
                Layout.preferredHeight: 30
                implicitWidth: Math.min(260, projectRow.implicitWidth + Theme.s2 * 2)
                radius: Theme.radiusMd
                color: wsPopup.opened ? Theme.bgActive : (projHover.hovered ? Theme.bgHover : "transparent")

                Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                HoverHandler { id: projHover; cursorShape: Qt.PointingHandCursor }
                TapHandler {
                    onTapped: {
                        if (wsPopup.opened) wsPopup.close()
                        else wsPopup.open()
                    }
                }

                RowLayout {
                    id: projectRow
                    anchors.fill: parent
                    anchors.leftMargin: Theme.s2
                    anchors.rightMargin: Theme.s2
                    spacing: Theme.s1 + 2

                    Icon { name: Icons.folder; size: 14; color: Theme.textSecondary }

                    Text {
                        Layout.maximumWidth: 190
                        text: root.projectName
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textBase
                        font.weight: Theme.weightSemiBold
                        color: Theme.textPrimary
                        elide: Text.ElideMiddle
                    }

                    Icon { name: Icons.chevronDown; size: 12; color: Theme.textMuted }
                }

                AppToolTip {
                    visible: projHover.hovered && !wsPopup.opened
                    text: root.activeProjectDir.length > 0 ? root.activeProjectDir : qsTr("Switch Workspace")
                    shortcut: "Ctrl+O"
                }

                // Multi-Workspace Dropdown Popup
                Popup {
                    id: wsPopup
                    x: 0
                    y: projectBtn.height + 6
                    width: 320
                    padding: Theme.s2
                    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

                    background: Rectangle {
                        radius: Theme.radiusLg
                        color: Theme.bgSurface
                        border.color: Theme.border
                        border.width: 1
                    }

                    contentItem: ColumnLayout {
                        spacing: Theme.s1

                        Text {
                            Layout.leftMargin: Theme.s2
                            Layout.topMargin: Theme.s1
                            text: qsTr("Workspaces")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            font.weight: Theme.weightSemiBold
                            color: Theme.textSecondary
                        }

                        Repeater {
                            model: root.workspaceList

                            delegate: Rectangle {
                                id: popWsRow
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: 40
                                radius: Theme.radiusMd
                                color: modelData.active
                                    ? Theme.accentSubtle
                                    : (popWsMa.containsMouse ? Theme.bgHover : "transparent")

                                MouseArea {
                                    id: popWsMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        wsPopup.close()
                                        if (!popWsRow.modelData.active) {
                                            Workbench.openProject(popWsRow.modelData.path)
                                        }
                                    }
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.s2
                                    anchors.rightMargin: Theme.s1 + 2
                                    spacing: Theme.s2

                                    StatusDot {
                                        size: 6
                                        color: popWsRow.modelData.active ? Theme.accent : Theme.textMuted
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1

                                        Text {
                                            Layout.fillWidth: true
                                            text: popWsRow.modelData.name
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textSm
                                            font.weight: popWsRow.modelData.active ? Theme.weightSemiBold : Theme.weightMedium
                                            color: Theme.textPrimary
                                            elide: Text.ElideMiddle
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: popWsRow.modelData.path
                                            font.family: Theme.fontMono
                                            font.pixelSize: 10
                                            color: Theme.textMuted
                                            elide: Text.ElideMiddle
                                        }
                                    }

                                    IconButton {
                                        visible: !popWsRow.modelData.active && popWsMa.containsMouse
                                        buttonSize: 22
                                        iconSize: 11
                                        iconName: Icons.close
                                        tooltipText: qsTr("Remove from list")
                                        onClicked: Settings.removeRecentProject(popWsRow.modelData.path)
                                    }
                                }
                            }
                        }

                        Divider { Layout.fillWidth: true }

                        AppButton {
                            Layout.fillWidth: true
                            buttonSize: "sm"
                            variant: "ghost"
                            iconName: Icons.folderOpen
                            text: qsTr("Open workspace folder...")
                            shortcutText: "Ctrl+O"
                            onClicked: {
                                wsPopup.close()
                                root.openProjectRequested()
                            }
                        }
                    }
                }
            }
        }

        Item { Layout.fillWidth: true }

        // Centre: Single Unified Connected Segmented Switcher (on Chat page) OR Quiet Page Title
        Rectangle {
            id: chatModeBar
            objectName: "chatModeBar"
            visible: root.activePage === 0
            implicitWidth: modeTabsRow.implicitWidth + 6
            implicitHeight: 32
            radius: Theme.radiusMd + 2
            color: Theme.bgElevated
            border.color: Theme.borderSubtle
            border.width: 1

            RowLayout {
                id: modeTabsRow
                anchors.centerIn: parent
                spacing: 2

                Repeater {
                    model: [
                        { id: "chat",   label: qsTr("Chat"),      icon: Icons.messageSquare, badge: 0,               alert: false },
                        { id: "stacks", label: qsTr("Stacks"),    icon: Icons.gauge,         badge: 0,               alert: root.hazardCount > 0 },
                        { id: "tasks",  label: qsTr("Tasks"),     icon: Icons.layers,        badge: root.taskCount,  alert: false },
                        { id: "flow",   label: qsTr("Info Flow"), icon: Icons.activity,      badge: 0,               alert: false }
                    ]

                    delegate: Rectangle {
                        id: mBtn
                        required property var modelData
                        readonly property bool sel: root.chatViewMode === modelData.id

                        implicitWidth: mRow.implicitWidth + Theme.s3
                        implicitHeight: 26
                        radius: Theme.radiusMd
                        color: sel ? Theme.bgSurface : (mHover.hovered ? Theme.bgHover : "transparent")
                        border.color: sel ? Theme.border : "transparent"
                        border.width: sel ? 1 : 0

                        Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                        HoverHandler { id: mHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.chatViewModeSelected(mBtn.modelData.id) }

                        RowLayout {
                            id: mRow
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                name: mBtn.modelData.icon
                                size: 13
                                color: mBtn.sel ? Theme.accent : (mHover.hovered ? Theme.textPrimary : Theme.textMuted)
                            }

                            Text {
                                text: mBtn.modelData.label
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                font.weight: mBtn.sel ? Theme.weightSemiBold : Theme.weightMedium
                                color: mBtn.sel ? Theme.textPrimary : (mHover.hovered ? Theme.textPrimary : Theme.textSecondary)
                            }

                            StatusDot {
                                visible: mBtn.modelData.alert
                                size: 5
                                color: Theme.hueRose
                            }

                            Text {
                                visible: mBtn.modelData.badge > 0
                                text: String(mBtn.modelData.badge)
                                font.family: Theme.fontMono
                                font.pixelSize: 10
                                color: mBtn.sel ? Theme.accent : Theme.textMuted
                            }
                        }
                    }
                }
            }
        }

        Text {
            visible: root.activePage !== 0
            text: root.pageTitle
            font.family: Theme.fontSans
            font.pixelSize: Theme.textMd
            font.weight: Theme.weightSemiBold
            color: Theme.textPrimary
        }

        Item { Layout.fillWidth: true }

        // Right: New ELF notice + Conditional Connect AI + Search (Ctrl+K) + Inspector Drawer Toggle
        RowLayout {
            spacing: Theme.s1 + 2

            Rectangle {
                id: elfNoticePill
                visible: Workbench.elfUpdatedNotice && !Workbench.flashing && !Workbench.building
                Layout.preferredHeight: 28
                implicitWidth: elfNoticeRow.implicitWidth + Theme.s2 * 2
                radius: Theme.radiusPill
                color: Theme.warningSubtle
                border.color: Theme.alpha(Theme.hueAmber, 0.42)
                border.width: 1

                RowLayout {
                    id: elfNoticeRow
                    anchors.centerIn: parent
                    spacing: 6

                    StatusDot { size: 6; color: Theme.hueAmber }

                    Text {
                        text: qsTr("New ELF")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textXs
                        font.weight: Theme.weightMedium
                        color: Theme.textPrimary
                    }

                    Text {
                        id: flashCtaText
                        text: qsTr("Flash")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textXs
                        font.weight: Theme.weightSemiBold
                        color: flashHover.hovered ? Theme.accentHover : Theme.accent
                        HoverHandler { id: flashHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler {
                            onTapped: Workbench.probeFlash(
                                (Workbench.target && Workbench.target.elfPath) ? Workbench.target.elfPath : "",
                                "",
                                true,
                                true,
                                true,
                                Settings.probeBackend || "jlink",
                                (Workbench.target && Workbench.target.device) ? Workbench.target.device : ""
                            )
                        }
                    }

                    Icon {
                        name: Icons.close
                        size: 11
                        color: dismissHover.hovered ? Theme.textPrimary : Theme.textMuted
                        HoverHandler { id: dismissHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: Workbench.dismissElfNotice() }
                    }
                }

                AppToolTip {
                    visible: flashHover.hovered
                    text: Workbench.elfUpdatedPath
                        ? qsTr("Flash updated %1").arg(Utils.basename(Workbench.elfUpdatedPath))
                        : qsTr("Flash updated ELF to target MCU")
                }
            }

            AppButton {
                visible: root.needsAiSetup
                buttonSize: "sm"
                variant: "primary"
                iconName: Icons.plugZap
                text: qsTr("Connect AI")
                onClicked: root.openAiConnectRequested("api")
            }

            IconButton {
                buttonSize: 30
                iconSize: 15
                iconName: Icons.search
                tooltipText: qsTr("Command Palette")
                shortcutText: "Ctrl+K"
                onClicked: root.openCommandPaletteRequested()
            }

            Rectangle {
                id: inspectorBtn
                Layout.preferredHeight: 30
                implicitWidth: inspRow.implicitWidth + Theme.s2 * 2 + 2
                radius: Theme.radiusMd
                color: root.pluginPanelVisible
                    ? Theme.accentSubtle
                    : (inspHover.hovered ? Theme.bgHover : "transparent")
                border.color: root.pluginPanelVisible ? Theme.alpha(Theme.accent, 0.40) : Theme.borderSubtle
                border.width: 1

                Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                HoverHandler { id: inspHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.togglePluginPanelRequested() }

                RowLayout {
                    id: inspRow
                    anchors.centerIn: parent
                    spacing: Theme.s1 + 2

                    Icon {
                        name: root.pluginPanelVisible ? Icons.panelRightClose : Icons.panelRightOpen
                        size: 14
                        color: root.pluginPanelVisible ? Theme.accent : Theme.textSecondary
                    }

                    Text {
                        text: qsTr("Hardware")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textSm
                        font.weight: root.pluginPanelVisible ? Theme.weightSemiBold : Theme.weightMedium
                        color: root.pluginPanelVisible ? Theme.accent : Theme.textPrimary
                    }
                }

                AppToolTip {
                    visible: inspHover.hovered
                    text: root.pluginPanelVisible ? qsTr("Hide Hardware Inspector") : qsTr("Show Hardware Inspector")
                    shortcut: "Ctrl+J"
                }
            }
        }
    }
}
