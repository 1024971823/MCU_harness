pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Rectangle {
    id: root
    property bool sidebarOpen: true
    property int activePage: 0
    property int pendingApprovalsCount: 0

    signal newChatRequested()
    signal loadSessionRequested(string sessionId)
    signal openProbeRequested()
    signal pageSelected(int index)
    signal collapseRequested()
    signal openLicenseRequested()
    signal openSettingsRequested()
    signal openProjectRequested()
    signal toastRequested(string msg, string level)

    readonly property int targetWidth: sidebarOpen ? Theme.threadsPanelWidth : 0
    property int animatedWidth: targetWidth

    Behavior on animatedWidth {
        enabled: Theme.animationsEnabled
        NumberAnimation {
            duration: 200
            easing.type: Theme.easingType
        }
    }

    Layout.preferredWidth: animatedWidth
    visible: animatedWidth > 0
    clip: true
    color: Theme.bgSidebar

    property int _modelRevision: 0

    readonly property var targetObj: Workbench.target || ({})
    readonly property var probeObj: Workbench.probe || ({})

    readonly property var navItems: [
        { page: 0, icon: Icons.messageSquare, label: qsTr("Chat"),    shortcut: "Ctrl+1" },
        { page: 1, icon: Icons.sparkles,      label: qsTr("Skills"),  shortcut: "Ctrl+2" },
        { page: 2, icon: Icons.puzzle,        label: qsTr("Tools"),   shortcut: "Ctrl+3" },
        { page: 3, icon: Icons.history,       label: qsTr("Archive"), shortcut: "Ctrl+4" }
    ]

    // Hidden proxy to read SessionModel roles safely under ComponentBehavior: Bound
    Item {
        visible: false
        Repeater {
            id: sessionsProxy
            model: Workbench.sessionsModel
            onCountChanged: root._modelRevision++
            delegate: Item {
                required property string sessionId
                required property int messageCount
                required property double updatedAt
                required property string updatedAtText
                required property string relativeTime
                required property string preview
                required property bool isCurrent
                required property string title
                required property bool archived
                required property bool pinned
                required property var tags
            }
        }
    }

    Connections {
        target: Workbench.sessionsModel
        function onDataChanged() { root._modelRevision++ }
        function onModelReset() { root._modelRevision++ }
        function onRowsInserted() { root._modelRevision++ }
        function onRowsRemoved() { root._modelRevision++ }
    }

    Connections {
        target: Settings
        function onLanguageChanged() { root._modelRevision++ }
    }

    // Active (non-archived) recent threads sorted cleanly: Pinned first, then chronological
    readonly property var activeRows: {
        var rev = root._modelRevision
        var lang = Settings.language
        void(rev); void(lang)

        var pinned = []
        var normal = []
        for (var i = 0; i < sessionsProxy.count; ++i) {
            var it = sessionsProxy.itemAt(i)
            if (!it) continue
            if (!!it["archived"]) continue
            var sid = it["sessionId"] || ""
            var prev = it["preview"] || ""
            var customTitle = it["title"] || ""
            var displayTitle = customTitle.length > 0 ? customTitle : (prev.length > 0 ? prev : sid)
            var isPinned = !!it["pinned"]

            var itemObj = {
                sessionId: sid,
                title: displayTitle,
                pinned: isPinned
            }
            if (isPinned) pinned.push(itemObj)
            else normal.push(itemObj)
        }
        return pinned.concat(normal)
    }

    // Right hairline border
    Divider {
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        orientation: Qt.Vertical
        width: 1
    }

    ColumnLayout {
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.rightMargin: 1
        width: Theme.threadsPanelWidth - 1
        spacing: 0

        // Minimal Wordmark Header + Collapse
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s4
            Layout.rightMargin: Theme.s2 + 2
            Layout.topMargin: Theme.s3
            Layout.bottomMargin: Theme.s2
            spacing: Theme.s2

            RhineLogoMark {
                size: 20
                animated: false
            }

            Text {
                Layout.fillWidth: true
                text: "MCU Harness"
                font.family: Theme.fontSans
                font.pixelSize: Theme.textMd
                font.weight: Theme.weightBold
                color: Theme.textPrimary
                elide: Text.ElideRight
            }

            IconButton {
                buttonSize: 28
                iconSize: 15
                iconName: Icons.panelLeftClose
                tooltipText: qsTr("Hide Sidebar")
                shortcutText: "Ctrl+B"
                onClicked: root.collapseRequested()
            }
        }

        // Solid Architectural Primary New Chat Button
        Item {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s3
            Layout.rightMargin: Theme.s3
            Layout.topMargin: Theme.s1
            Layout.bottomMargin: Theme.s2 + 2
            implicitHeight: 34

            GradientButton {
                anchors.fill: parent
                buttonSize: "md"
                iconName: Icons.squarePen
                text: qsTr("New chat")
                tooltipText: qsTr("Start a new conversation")
                shortcutText: "Ctrl+N"
                onClicked: root.newChatRequested()
            }
        }

        // Clean 4-item Primary Navigation
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s2 + 2
            Layout.rightMargin: Theme.s2 + 2
            Layout.bottomMargin: Theme.s2 + 2
            spacing: 2

            Repeater {
                model: root.navItems

                delegate: Rectangle {
                    id: navRow
                    required property var modelData
                    readonly property bool isActive: root.activePage === modelData.page

                    Layout.fillWidth: true
                    implicitHeight: 32
                    radius: Theme.radiusMd
                    color: isActive ? Theme.bgActive : (navHover.hovered ? Theme.bgHover : "transparent")

                    Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                    HoverHandler { id: navHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: root.pageSelected(navRow.modelData.page) }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.s2 + 2
                        anchors.rightMargin: Theme.s2 + 2
                        spacing: Theme.s2 + 2

                        Icon {
                            name: navRow.modelData.icon
                            size: 14
                            color: navRow.isActive ? Theme.accent : (navHover.hovered ? Theme.textPrimary : Theme.textSecondary)
                        }

                        Text {
                            Layout.fillWidth: true
                            text: navRow.modelData.label
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textBase
                            font.weight: navRow.isActive ? Theme.weightSemiBold : Theme.weightMedium
                            color: navRow.isActive ? Theme.textPrimary : (navHover.hovered ? Theme.textPrimary : Theme.textSecondary)
                            elide: Text.ElideRight
                        }

                        StatusDot {
                            visible: navRow.modelData.page === 0 && root.pendingApprovalsCount > 0
                            size: 6
                            color: Theme.hueAmber
                        }
                    }
                }
            }
        }

        Divider { Layout.fillWidth: true }

        // Quiet Recent Conversations Label
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s4
            Layout.rightMargin: Theme.s3
            Layout.topMargin: Theme.s3
            Layout.bottomMargin: Theme.s1
            text: qsTr("Recent")
            font.family: Theme.fontSans
            font.pixelSize: Theme.textSm
            font.weight: Theme.weightMedium
            color: Theme.textMuted
        }

        // Clean Active Threads List
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: threadsList
                anchors.fill: parent
                anchors.bottomMargin: Theme.s2
                clip: true
                spacing: 2
                model: root.activeRows
                ScrollBar.vertical: AppScrollBar {}

                delegate: Rectangle {
                    id: sessBtn
                    required property var modelData
                    readonly property bool isActive: modelData.sessionId === Workbench.sessionId && root.activePage === 0

                    width: threadsList.width - Theme.s2 * 2
                    x: Theme.s2
                    height: 34
                    radius: Theme.radiusMd
                    color: isActive ? Theme.bgActive : (sessMa.containsMouse ? Theme.bgHover : "transparent")

                    Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                    MouseArea {
                        id: sessMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.loadSessionRequested(sessBtn.modelData.sessionId)
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.s2 + 2
                        anchors.rightMargin: Theme.s1 + 2
                        spacing: 6

                        Icon {
                            visible: sessBtn.modelData.pinned
                            name: Icons.pin
                            size: 12
                            color: Theme.accent
                        }

                        Text {
                            Layout.fillWidth: true
                            text: sessBtn.modelData.title || ""
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            font.weight: sessBtn.isActive ? Theme.weightSemiBold : Theme.weightNormal
                            color: sessBtn.isActive ? Theme.textPrimary : Theme.textSecondary
                            elide: Text.ElideRight
                        }

                        RowLayout {
                            visible: sessMa.containsMouse
                            spacing: 2

                            IconButton {
                                buttonSize: 22
                                iconSize: 12
                                iconName: Icons.pin
                                active: !!sessBtn.modelData.pinned
                                iconColor: sessBtn.modelData.pinned ? Theme.accent : Theme.textMuted
                                tooltipText: sessBtn.modelData.pinned ? qsTr("Unpin thread") : qsTr("Pin thread")
                                onClicked: {
                                    var next = !sessBtn.modelData.pinned
                                    Workbench.setSessionPinned(sessBtn.modelData.sessionId, next)
                                    root.toastRequested(next ? qsTr("Thread pinned") : qsTr("Thread unpinned"), "info")
                                }
                            }

                            IconButton {
                                buttonSize: 22
                                iconSize: 12
                                iconName: Icons.box
                                iconColor: Theme.textMuted
                                tooltipText: qsTr("Archive thread")
                                onClicked: {
                                    Workbench.setSessionArchived(sessBtn.modelData.sessionId, true)
                                    root.toastRequested(qsTr("Thread archived"), "info")
                                }
                            }
                        }
                    }
                }
            }

            Text {
                visible: threadsList.count === 0
                anchors.centerIn: parent
                width: parent.width - Theme.s6
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: qsTr("No active chats")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                color: Theme.textMuted
            }
        }

        Divider { Layout.fillWidth: true }

        // Quiet Compact 42px Footer: Target Probe dot + Theme + Settings
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 42
            Layout.leftMargin: Theme.s2 + 2
            Layout.rightMargin: Theme.s2 + 2
            spacing: Theme.s1

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 30
                radius: Theme.radiusMd
                color: targetHover.hovered ? Theme.bgHover : "transparent"

                HoverHandler { id: targetHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.openProbeRequested() }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.s2
                    anchors.rightMargin: Theme.s2
                    spacing: 6

                    StatusDot {
                        size: 6
                        color: root.probeObj.connected
                            ? (root.probeObj.halted ? Theme.hueAmber : Theme.hueEmerald)
                            : Theme.textMuted
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.targetObj.device || qsTr("No Target")
                        font.family: Theme.fontMono
                        font.pixelSize: Theme.textXs
                        color: Theme.textSecondary
                        elide: Text.ElideRight
                    }
                }

                AppToolTip {
                    visible: targetHover.hovered
                    text: root.probeObj.connected ? qsTr("Open Debug Probe") : qsTr("Connect Debug Probe")
                }
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Theme.isDark ? Icons.sun : Icons.moon
                tooltipText: Theme.isDark ? qsTr("Switch to Light Theme") : qsTr("Switch to Dark Theme")
                onClicked: Settings.setTheme(Theme.isDark ? "light" : "dark")
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.settings
                active: root.activePage === 4
                tooltipText: qsTr("Settings")
                shortcutText: "Ctrl+,"
                onClicked: root.openSettingsRequested()
            }
        }
    }
}
