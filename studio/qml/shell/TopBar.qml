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

    signal openProjectRequested()
    signal toggleThreadsRequested()
    signal togglePluginPanelRequested()
    signal openCommandPaletteRequested()
    signal openAiConnectRequested(string tab)

    implicitHeight: Theme.topBarHeight
    color: Theme.bgCanvas

    readonly property var targetObj: Workbench.target || ({})
    readonly property string activeProjectDir: targetObj.projectDir || Settings.projectDir || ""
    readonly property string projectName: activeProjectDir.length > 0 ? Utils.basename(activeProjectDir) : qsTr("No Project")
    readonly property string deviceName: targetObj.device || ""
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

    // Hidden proxy to look up the active session preview/title for current Workbench.sessionId
    Item {
        visible: false
        Repeater {
            id: sessionLookup
            model: Workbench.sessionsModel
            delegate: Item {
                required property string sessionId
                required property string preview
                required property string title
            }
        }
    }

    readonly property string sectionCode: {
        switch (root.activePage) {
        case 0: return "SEC-01"
        case 1: return "SEC-02"
        case 2: return "SEC-03"
        case 3: return "SEC-04"
        case 4: return "SEC-05"
        case 5: return "SEC-06"
        default: return "SEC-01"
        }
    }

    readonly property string activeTitle: {
        if (root.activePage === 1) return qsTr("Embedded AI Skills")
        if (root.activePage === 2) return qsTr("Telemetry & Plugins")
        if (root.activePage === 3) return qsTr("Session Archive")
        if (root.activePage === 4) return qsTr("System Configuration")
        if (root.activePage === 5) return qsTr("Telemetry Fullscreen")

        if (Workbench.messagesModel && Workbench.messagesModel.count === 0) {
            return qsTr("New thread")
        }
        var sid = Workbench.sessionId || ""
        for (var i = 0; i < sessionLookup.count; ++i) {
            var it = sessionLookup.itemAt(i)
            if (it && it["sessionId"] === sid) {
                var t = it["title"]
                if (t && t.length > 0) return t
                var prev = it["preview"]
                return prev && prev.length > 0 ? prev : sid
            }
        }
        return sid.length > 0 ? sid : qsTr("New thread")
    }

    readonly property string engineLabel: {
        if (Workbench.engineStatus === "ready") return qsTr("Ready")
        if (Workbench.engineStatus === "error") return qsTr("Offline")
        return qsTr("Starting")
    }

    readonly property color engineHue: {
        if (Workbench.engineStatus === "ready") return Theme.hueEmerald
        if (Workbench.engineStatus === "error") return Theme.hueRose
        return Theme.hueAmber
    }

    Divider {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.s3
        anchors.rightMargin: Theme.s3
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

        RhineLogoMark {
            visible: !root.threadsVisible
            size: 22
            animated: false
        }

        // Workspace & MCU Switcher Pill
        Rectangle {
            id: projectPill
            Layout.preferredHeight: 30
            implicitWidth: Math.min(340, projectRow.implicitWidth + Theme.s3 * 2)
            radius: Theme.radiusMd + 1
            color: wsPopup.opened ? Theme.bgActive : (projHover.hovered ? Theme.bgHover : Theme.bgSurface)
            border.color: wsPopup.opened ? Theme.accent : (projHover.hovered ? Theme.borderStrong : Theme.borderSubtle)
            border.width: 1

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
                anchors.leftMargin: Theme.s2 + 2
                anchors.rightMargin: Theme.s2 + 2
                spacing: Theme.s2

                Icon { name: Icons.folder; size: 14; color: Theme.accent }

                Text {
                    Layout.maximumWidth: 150
                    text: root.projectName
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    font.weight: Theme.weightSemiBold
                    color: Theme.textPrimary
                    elide: Text.ElideMiddle
                }

                Pill {
                    visible: root.deviceName.length > 0
                    text: root.deviceName
                    hue: Theme.hueAmber
                    compact: true
                }

                Icon { name: Icons.chevronDown; size: 12; color: Theme.textMuted }
            }

            AppToolTip {
                visible: projHover.hovered && !wsPopup.opened
                text: root.activeProjectDir.length > 0 ? root.activeProjectDir : qsTr("Switch or Open Workspace")
                shortcut: "Ctrl+O"
            }

            // Codex Workspace Dropdown Popup
            Popup {
                id: wsPopup
                x: 0
                y: projectPill.height + 6
                width: 340
                padding: Theme.s2
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

                background: Rectangle {
                    radius: Theme.radiusLg
                    color: Theme.bgSurface
                    border.color: Theme.border
                    border.width: 1
                }

                contentItem: ColumnLayout {
                    spacing: Theme.s1 + 2

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.s1
                        Layout.rightMargin: Theme.s1
                        spacing: Theme.s2

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("SWITCH WORKSPACE")
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            font.weight: Theme.weightBold
                            font.letterSpacing: 0.8
                            color: Theme.textMuted
                        }

                        Text {
                            text: String(root.workspaceList.length)
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            color: Theme.accent
                        }
                    }

                    Repeater {
                        model: root.workspaceList

                        delegate: Rectangle {
                            id: popWsRow
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: 42
                            radius: Theme.radiusMd
                            color: modelData.active
                                ? Theme.accentSubtle
                                : (popWsMa.containsMouse ? Theme.bgHover : "transparent")
                            border.color: modelData.active ? Theme.alpha(Theme.accent, 0.35) : "transparent"
                            border.width: 1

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
                                    size: 7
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
                                    buttonSize: 24
                                    iconSize: 12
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
                        variant: "secondary"
                        iconName: Icons.folderOpen
                        text: qsTr("Open / Add Workspace Folder...")
                        shortcutText: "Ctrl+O"
                        onClicked: {
                            wsPopup.close()
                            root.openProjectRequested()
                        }
                    }
                }
            }
        }

        // Centre: Section Tag + Active Thread / Page Title
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            RowLayout {
                anchors.centerIn: parent
                width: Math.min(implicitWidth, parent.width - Theme.s4)
                spacing: Theme.s2

                Text {
                    text: root.sectionCode
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.weight: Theme.weightBold
                    color: Theme.accent
                }

                Text {
                    text: "//"
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    color: Theme.textMuted
                }

                Text {
                    Layout.fillWidth: true
                    text: root.activeTitle
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textBase
                    font.weight: Theme.weightSemiBold
                    color: Theme.textPrimary
                    elide: Text.ElideRight
                }
            }
        }

        Pill {
            clickable: root.needsAiSetup
            text: root.needsAiSetup ? qsTr("Connect AI") : root.engineLabel
            hue: root.needsAiSetup ? Theme.hueAmber : root.engineHue
            dot: true
            dotPulsing: Workbench.turnRunning || Workbench.engineStatus === "starting"
            tooltipText: root.needsAiSetup
                ? qsTr("Connect an API key or sign in to enable AI chat")
                : (Workbench.engineError && Workbench.engineError.length > 0
                    ? Workbench.engineError
                    : qsTr("Agent engine status: %1").arg(root.engineLabel))
            onClicked: {
                if (root.needsAiSetup) root.openAiConnectRequested("api")
            }
        }

        Rectangle {
            id: cmdPill
            Layout.preferredHeight: 30
            implicitWidth: cmdRow.implicitWidth + Theme.s2 * 2 + 2
            radius: Theme.radiusMd + 1
            color: cmdHover.hovered ? Theme.bgHover : Theme.bgSurface
            border.color: cmdHover.hovered ? Theme.borderStrong : Theme.borderSubtle
            border.width: 1

            Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

            HoverHandler { id: cmdHover; cursorShape: Qt.PointingHandCursor }
            TapHandler { onTapped: root.openCommandPaletteRequested() }

            RowLayout {
                id: cmdRow
                anchors.centerIn: parent
                spacing: Theme.s2

                Icon { name: Icons.search; size: 13; color: Theme.textMuted }
                Text { text: qsTr("Search"); font.family: Theme.fontSans; font.pixelSize: Theme.textSm; color: Theme.textMuted }
                Kbd { text: "Ctrl+K" }
            }

            AppToolTip {
                visible: cmdHover.hovered
                text: qsTr("Open Command Palette")
                shortcut: "Ctrl+K"
            }
        }

        IconButton {
            buttonSize: 30
            iconSize: 15
            iconName: Icons.languages
            tooltipText: Settings.language === "zh_CN" ? qsTr("Switch to English") : qsTr("Switch to 中文")
            onClicked: Settings.setLanguage(Settings.language === "zh_CN" ? "en" : "zh_CN")
        }

        Rectangle {
            id: inspectorBtn
            Layout.preferredHeight: 30
            implicitWidth: inspRow.implicitWidth + Theme.s2 * 2 + 4
            radius: Theme.radiusMd + 1
            color: root.pluginPanelVisible
                ? Theme.accentSubtle
                : (inspHover.hovered ? Theme.bgHover : Theme.bgSurface)
            border.color: root.pluginPanelVisible
                ? Theme.alpha(Theme.accent, 0.55)
                : (inspHover.hovered ? Theme.borderStrong : Theme.borderSubtle)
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
                    text: qsTr("Inspector")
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
