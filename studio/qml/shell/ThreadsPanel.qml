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
            duration: 210
            easing.type: Theme.easingType
        }
    }

    Layout.preferredWidth: animatedWidth
    visible: animatedWidth > 0
    clip: true
    color: Theme.bgSidebar

    property string searchQuery: ""
    property string threadFilter: "active" // "active" | "pinned" | "archived"
    property bool workspaceMenuOpen: false
    property int _modelRevision: 0

    readonly property var targetObj: Workbench.target || ({})
    readonly property var probeObj: Workbench.probe || ({})
    readonly property string activeProjectDir: targetObj.projectDir || Settings.projectDir || ""
    readonly property string activeProjectName: activeProjectDir.length > 0 ? Utils.basename(activeProjectDir) : qsTr("No Workspace")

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

    readonly property var navItems: [
        { page: 0, icon: Icons.messageSquare, label: qsTr("Threads"),  shortcut: "Ctrl+1" },
        { page: 1, icon: Icons.sparkles,      label: qsTr("Skills"),   shortcut: "Ctrl+2" },
        { page: 2, icon: Icons.puzzle,        label: qsTr("Plugins"),  shortcut: "Ctrl+3" },
        { page: 3, icon: Icons.history,       label: qsTr("History"),  shortcut: "Ctrl+4" }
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

    readonly property var filterCounts: {
        var rev = root._modelRevision
        void(rev)
        var act = 0
        var pin = 0
        var arc = 0
        for (var i = 0; i < sessionsProxy.count; ++i) {
            var it = sessionsProxy.itemAt(i)
            if (!it) continue
            var isArc = !!it["archived"]
            var isPin = !!it["pinned"]
            if (isArc) {
                arc++
            } else {
                act++
                if (isPin) pin++
            }
        }
        return ({ active: act, pinned: pin, archived: arc })
    }

    readonly property var groupedRows: {
        var rev = root._modelRevision
        var activeSid = Workbench.sessionId || ""
        var q = root.searchQuery.trim().toLowerCase()
        var filt = root.threadFilter
        var lang = Settings.language
        void(rev); void(activeSid); void(lang)

        var now = new Date()
        var startToday = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime() / 1000.0
        var startYesterday = startToday - 86400.0

        var buckets = { pinned: [], today: [], yesterday: [], earlier: [] }

        for (var i = 0; i < sessionsProxy.count; ++i) {
            var it = sessionsProxy.itemAt(i)
            if (!it) continue
            var sid = it["sessionId"] || ""
            var prev = it["preview"] || ""
            var customTitle = it["title"] || ""
            var isArchived = !!it["archived"]
            var isPinned = !!it["pinned"]
            var tagList = it["tags"] || []

            if (filt === "archived" && !isArchived) continue
            if (filt === "active" && isArchived) continue
            if (filt === "pinned" && (isArchived || !isPinned)) continue

            if (q.length > 0) {
                var hay = (sid + " " + prev + " " + customTitle + " " + tagList.join(" ")).toLowerCase()
                if (hay.indexOf(q) === -1) continue
            }

            var upd = it["updatedAt"] || 0
            var relText = "-"
            if (upd > 0) {
                var delta = Math.max(0, Math.floor(now.getTime() / 1000.0 - upd))
                if (delta < 60) relText = qsTr("Just now")
                else if (delta < 3600) relText = qsTr("%1m").arg(Math.floor(delta / 60))
                else if (delta < 86400) relText = qsTr("%1h").arg(Math.floor(delta / 3600))
                else relText = qsTr("%1d").arg(Math.floor(delta / 86400))
            }

            var displayTitle = customTitle.length > 0 ? customTitle : (prev.length > 0 ? prev : sid)
            var itemObj = {
                isHeader: false,
                sessionId: sid,
                title: displayTitle,
                preview: qsTr("%1 msgs").arg(it["messageCount"] || 0),
                timestamp: relText,
                updatedAt: upd,
                archived: isArchived,
                pinned: isPinned,
                firstTag: tagList.length > 0 ? String(tagList[0]) : ""
            }

            if (filt === "active" && isPinned) buckets.pinned.push(itemObj)
            else if (itemObj.updatedAt >= startToday) buckets.today.push(itemObj)
            else if (itemObj.updatedAt >= startYesterday) buckets.yesterday.push(itemObj)
            else buckets.earlier.push(itemObj)
        }

        var rows = []
        if (buckets.pinned.length > 0) {
            rows.push({ isHeader: true, groupTitle: qsTr("Pinned"), sessionId: "", title: "", preview: "", timestamp: "", archived: false, pinned: false, firstTag: "" })
            for (var p = 0; p < buckets.pinned.length; ++p) rows.push(buckets.pinned[p])
        }
        if (buckets.today.length > 0) {
            rows.push({ isHeader: true, groupTitle: qsTr("Today"), sessionId: "", title: "", preview: "", timestamp: "", archived: false, pinned: false, firstTag: "" })
            for (var a = 0; a < buckets.today.length; ++a) rows.push(buckets.today[a])
        }
        if (buckets.yesterday.length > 0) {
            rows.push({ isHeader: true, groupTitle: qsTr("Yesterday"), sessionId: "", title: "", preview: "", timestamp: "", archived: false, pinned: false, firstTag: "" })
            for (var b = 0; b < buckets.yesterday.length; ++b) rows.push(buckets.yesterday[b])
        }
        if (buckets.earlier.length > 0) {
            rows.push({ isHeader: true, groupTitle: qsTr("Earlier"), sessionId: "", title: "", preview: "", timestamp: "", archived: false, pinned: false, firstTag: "" })
            for (var c = 0; c < buckets.earlier.length; ++c) rows.push(buckets.earlier[c])
        }
        return rows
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

        // Brand Header: Rhine Lab Insignia + Collapse
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s3 + 2
            Layout.rightMargin: Theme.s2 + 2
            Layout.topMargin: Theme.s3
            Layout.bottomMargin: Theme.s2
            spacing: Theme.s2 + 2

            RhineLogoMark {
                size: 26
                animated: false
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s1 + 2

                    Text {
                        text: "RHINE // MCU"
                        font.family: Theme.fontMono
                        font.pixelSize: Theme.textSm
                        font.weight: Theme.weightBold
                        font.letterSpacing: 0.6
                        color: Theme.textPrimary
                    }

                    Rectangle {
                        implicitWidth: tagTxt.implicitWidth + 8
                        implicitHeight: 15
                        radius: Theme.radiusSm
                        color: Theme.accentSubtle
                        border.color: Theme.alpha(Theme.accent, 0.35)
                        border.width: 1

                        Text {
                            id: tagTxt
                            anchors.centerIn: parent
                            text: "RL-H5"
                            font.family: Theme.fontMono
                            font.pixelSize: 9
                            font.weight: Theme.weightBold
                            color: Theme.accent
                        }
                    }
                }

                Text {
                    text: qsTr("HARNESS TERMINAL")
                    font.family: Theme.fontMono
                    font.pixelSize: 9
                    font.letterSpacing: 0.8
                    color: Theme.textMuted
                }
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

        // Codex-style Multi-Workspace Switcher Card
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s3
            Layout.rightMargin: Theme.s3
            Layout.bottomMargin: Theme.s2
            spacing: Theme.s1

            Rectangle {
                id: wsTrigger
                Layout.fillWidth: true
                implicitHeight: wsTriggerCol.implicitHeight + Theme.s2 * 2
                radius: Theme.radiusMd + 1
                color: wsHover.hovered ? Theme.bgHover : Theme.bgSurface
                border.color: root.workspaceMenuOpen
                    ? Theme.accent
                    : (wsHover.hovered ? Theme.borderStrong : Theme.borderSubtle)
                border.width: 1

                Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                Behavior on border.color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                HoverHandler { id: wsHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.workspaceMenuOpen = !root.workspaceMenuOpen }

                ColumnLayout {
                    id: wsTriggerCol
                    anchors.fill: parent
                    anchors.margins: Theme.s2
                    spacing: 2

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        Icon { name: Icons.folderOpen; size: 13; color: Theme.accent }

                        Text {
                            Layout.fillWidth: true
                            text: root.activeProjectName
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideMiddle
                        }

                        Text {
                            visible: root.workspaceList.length > 1
                            text: String(root.workspaceList.length)
                            font.family: Theme.fontMono
                            font.pixelSize: 9
                            color: Theme.textMuted
                        }

                        Icon {
                            name: root.workspaceMenuOpen ? Icons.chevronUp : Icons.chevronsUpDown
                            size: 12
                            color: Theme.textMuted
                        }
                    }

                    Text {
                        visible: root.activeProjectDir.length > 0
                        Layout.fillWidth: true
                        text: root.activeProjectDir
                        font.family: Theme.fontMono
                        font.pixelSize: 9
                        color: Theme.textMuted
                        elide: Text.ElideMiddle
                    }
                }
            }

            // Inline expandable Workspace list
            Rectangle {
                visible: root.workspaceMenuOpen
                Layout.fillWidth: true
                implicitHeight: wsMenuCol.implicitHeight + Theme.s2 * 2
                radius: Theme.radiusMd + 1
                color: Theme.bgSurface
                border.color: Theme.border
                border.width: 1

                ColumnLayout {
                    id: wsMenuCol
                    anchors.fill: parent
                    anchors.margins: Theme.s2
                    spacing: 3

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("WORKSPACES")
                        font.family: Theme.fontMono
                        font.pixelSize: 9
                        font.weight: Theme.weightBold
                        font.letterSpacing: 0.8
                        color: Theme.textMuted
                    }

                    Repeater {
                        model: root.workspaceList

                        delegate: Rectangle {
                            id: wsRow
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: 30
                            radius: Theme.radiusSm + 1
                            color: modelData.active
                                ? Theme.accentSubtle
                                : (wsRowMa.containsMouse ? Theme.bgHover : "transparent")

                            MouseArea {
                                id: wsRowMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (!wsRow.modelData.active) {
                                        Workbench.openProject(wsRow.modelData.path)
                                        root.toastRequested(qsTr("Switched workspace: %1").arg(wsRow.modelData.name), "info")
                                    }
                                    root.workspaceMenuOpen = false
                                }
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.s2
                                anchors.rightMargin: Theme.s1
                                spacing: Theme.s1 + 2

                                StatusDot {
                                    size: 6
                                    color: wsRow.modelData.active ? Theme.accent : Theme.textMuted
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: wsRow.modelData.name
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    font.weight: wsRow.modelData.active ? Theme.weightSemiBold : Theme.weightMedium
                                    color: Theme.textPrimary
                                    elide: Text.ElideMiddle
                                }

                                IconButton {
                                    visible: !wsRow.modelData.active && wsRowMa.containsMouse
                                    buttonSize: 20
                                    iconSize: 11
                                    iconName: Icons.close
                                    tooltipText: qsTr("Remove from list")
                                    onClicked: Settings.removeRecentProject(wsRow.modelData.path)
                                }
                            }
                        }
                    }

                    Divider { Layout.fillWidth: true }

                    AppButton {
                        Layout.fillWidth: true
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Icons.plus
                        text: qsTr("Add Workspace Folder...")
                        onClicked: {
                            root.workspaceMenuOpen = false
                            root.openProjectRequested()
                        }
                    }
                }
            }
        }

        // Primary Codex-style New Thread CTA
        Item {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s3
            Layout.rightMargin: Theme.s3
            Layout.bottomMargin: Theme.s2
            implicitHeight: 34

            GradientButton {
                anchors.fill: parent
                buttonSize: "md"
                iconName: Icons.squarePen
                text: qsTr("New thread")
                tooltipText: qsTr("Start a new conversation thread")
                shortcutText: "Ctrl+N"
                onClicked: root.newChatRequested()
            }
        }

        // Clean Codex-style Workspace Navigation Items
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s2 + 2
            Layout.rightMargin: Theme.s2 + 2
            Layout.bottomMargin: Theme.s2
            spacing: 2

            Repeater {
                model: root.navItems

                delegate: Rectangle {
                    id: navRow
                    required property var modelData
                    readonly property bool isActive: root.activePage === modelData.page

                    Layout.fillWidth: true
                    implicitHeight: 32
                    radius: Theme.radiusMd + 1
                    color: isActive ? Theme.bgActive : (navHover.hovered ? Theme.bgHover : "transparent")

                    Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                    Rectangle {
                        visible: navRow.isActive
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        anchors.topMargin: 7
                        anchors.bottomMargin: 7
                        width: 3
                        radius: 1.5
                        color: Theme.accent
                    }

                    HoverHandler { id: navHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: root.pageSelected(navRow.modelData.page) }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.s3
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

                        Rectangle {
                            visible: navRow.modelData.page === 0 && root.pendingApprovalsCount > 0
                            implicitWidth: Math.max(18, pendingTxt.implicitWidth + 8)
                            implicitHeight: 16
                            radius: Theme.radiusPill
                            color: Theme.hueAmber

                            Text {
                                id: pendingTxt
                                anchors.centerIn: parent
                                text: String(root.pendingApprovalsCount)
                                font.family: Theme.fontMono
                                font.pixelSize: 10
                                font.weight: Theme.weightBold
                                color: "#FFFFFF"
                            }
                        }

                        Text {
                            visible: navHover.hovered && !(navRow.modelData.page === 0 && root.pendingApprovalsCount > 0)
                            text: navRow.modelData.shortcut
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            color: Theme.textMuted
                        }
                    }
                }
            }
        }

        Divider { Layout.fillWidth: true }

        // Threads Header + Filter Tabs (Active / Pinned / Archived) + Search
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s3
            Layout.rightMargin: Theme.s3
            Layout.topMargin: Theme.s2 + 2
            Layout.bottomMargin: Theme.s1 + 2
            spacing: Theme.s1 + 2

            RowLayout {
                Layout.fillWidth: true
                spacing: 4

                Repeater {
                    model: [
                        { id: "active",   label: qsTr("Active"),   cnt: root.filterCounts.active },
                        { id: "pinned",   label: qsTr("Pinned"),   cnt: root.filterCounts.pinned },
                        { id: "archived", label: qsTr("Archived"), cnt: root.filterCounts.archived }
                    ]

                    delegate: Rectangle {
                        id: fTab
                        required property var modelData
                        readonly property bool sel: root.threadFilter === modelData.id

                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: 24
                        radius: Theme.radiusSm + 1
                        color: sel ? Theme.bgSurface : (fHover.hovered ? Theme.bgHover : "transparent")
                        border.color: sel ? Theme.border : "transparent"
                        border.width: 1

                        HoverHandler { id: fHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.threadFilter = fTab.modelData.id }

                        Row {
                            anchors.centerIn: parent
                            spacing: 3

                            Text {
                                text: fTab.modelData.label
                                font.family: Theme.fontSans
                                font.pixelSize: 11
                                font.weight: fTab.sel ? Theme.weightSemiBold : Theme.weightMedium
                                color: fTab.sel ? Theme.textPrimary : Theme.textSecondary
                            }

                            Text {
                                visible: fTab.modelData.cnt > 0
                                text: String(fTab.modelData.cnt)
                                font.family: Theme.fontMono
                                font.pixelSize: 9
                                color: fTab.sel ? Theme.accent : Theme.textMuted
                            }
                        }
                    }
                }
            }

            SearchField {
                Layout.fillWidth: true
                fieldHeight: 28
                placeholderText: qsTr("Filter threads...")
                text: root.searchQuery
                onTextEdited: root.searchQuery = text
                onCleared: root.searchQuery = ""
            }
        }

        // Grouped Sessions List with Pin & Archive Controls
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: threadsList
                anchors.fill: parent
                anchors.topMargin: Theme.s1
                anchors.bottomMargin: Theme.s1
                clip: true
                spacing: 2
                model: root.groupedRows
                ScrollBar.vertical: AppScrollBar {}

                delegate: Item {
                    id: rowWrap
                    required property var modelData

                    width: threadsList.width
                    height: modelData.isHeader ? 24 : 42

                    Text {
                        visible: rowWrap.modelData.isHeader
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.leftMargin: Theme.s3 + 2
                        anchors.rightMargin: Theme.s3
                        anchors.bottomMargin: 3
                        text: rowWrap.modelData.groupTitle || ""
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightSemiBold
                        font.letterSpacing: 0.6
                        color: Theme.textMuted
                    }

                    Rectangle {
                        id: sessBtn
                        visible: !rowWrap.modelData.isHeader
                        readonly property bool isActive: !rowWrap.modelData.isHeader
                            && rowWrap.modelData.sessionId === Workbench.sessionId
                            && root.activePage === 0

                        anchors.fill: parent
                        anchors.leftMargin: Theme.s2
                        anchors.rightMargin: Theme.s2
                        radius: Theme.radiusMd + 1
                        color: isActive ? Theme.bgActive : (sessMa.containsMouse ? Theme.bgHover : "transparent")

                        Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                        Rectangle {
                            visible: sessBtn.isActive
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            anchors.topMargin: 8
                            anchors.bottomMargin: 8
                            width: 2
                            radius: 1
                            color: Theme.accent
                        }

                        // Sibling MouseArea underneath RowLayout so inline IconButtons capture clicks without triggering row open
                        MouseArea {
                            id: sessMa
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: !rowWrap.modelData.isHeader
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.loadSessionRequested(rowWrap.modelData.sessionId)
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.s3
                            anchors.rightMargin: Theme.s1 + 2
                            spacing: 6

                            Icon {
                                name: rowWrap.modelData.pinned ? Icons.pin : Icons.messageSquare
                                size: 13
                                color: rowWrap.modelData.pinned
                                    ? Theme.accent
                                    : (sessBtn.isActive ? Theme.accent : Theme.textMuted)
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1

                                Text {
                                    Layout.fillWidth: true
                                    text: rowWrap.modelData.title || ""
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textSm
                                    font.weight: sessBtn.isActive ? Theme.weightSemiBold : Theme.weightNormal
                                    color: sessBtn.isActive ? Theme.textPrimary : Theme.textSecondary
                                    elide: Text.ElideRight
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 4
                                    visible: (rowWrap.modelData.firstTag || "").length > 0

                                    Rectangle {
                                        implicitWidth: tLbl.implicitWidth + 8
                                        implicitHeight: 13
                                        radius: 3
                                        color: Theme.alpha(Theme.hueCyan, Theme.isDark ? 0.14 : 0.10)
                                        border.color: Theme.alpha(Theme.hueCyan, 0.30)
                                        border.width: 1

                                        Text {
                                            id: tLbl
                                            anchors.centerIn: parent
                                            text: rowWrap.modelData.firstTag || ""
                                            font.family: Theme.fontMono
                                            font.pixelSize: 8
                                            color: Theme.hueCyan
                                        }
                                    }
                                }
                            }

                            Text {
                                visible: !sessMa.containsMouse
                                text: rowWrap.modelData.timestamp || ""
                                font.family: Theme.fontMono
                                font.pixelSize: 10
                                color: Theme.textMuted
                            }

                            // Hover Marking / Archive Buttons
                            RowLayout {
                                visible: sessMa.containsMouse
                                spacing: 2

                                IconButton {
                                    buttonSize: 22
                                    iconSize: 12
                                    iconName: Icons.pin
                                    active: !!rowWrap.modelData.pinned
                                    iconColor: rowWrap.modelData.pinned ? Theme.accent : Theme.textMuted
                                    tooltipText: rowWrap.modelData.pinned ? qsTr("Unpin thread") : qsTr("Pin thread")
                                    onClicked: {
                                        var next = !rowWrap.modelData.pinned
                                        Workbench.setSessionPinned(rowWrap.modelData.sessionId, next)
                                        root.toastRequested(next ? qsTr("Thread pinned") : qsTr("Thread unpinned"), "info")
                                    }
                                }

                                IconButton {
                                    buttonSize: 22
                                    iconSize: 12
                                    iconName: rowWrap.modelData.archived ? Icons.rotateCcw : Icons.box
                                    iconColor: rowWrap.modelData.archived ? Theme.hueEmerald : Theme.textMuted
                                    tooltipText: rowWrap.modelData.archived ? qsTr("Restore from archive") : qsTr("Archive thread")
                                    onClicked: {
                                        var nextArc = !rowWrap.modelData.archived
                                        Workbench.setSessionArchived(rowWrap.modelData.sessionId, nextArc)
                                        root.toastRequested(nextArc ? qsTr("Thread archived") : qsTr("Thread restored"), "info")
                                    }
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
                text: {
                    if (root.searchQuery.trim().length > 0) return qsTr("No matching threads")
                    if (root.threadFilter === "archived") return qsTr("No archived threads")
                    if (root.threadFilter === "pinned") return qsTr("No pinned threads")
                    return qsTr("No threads yet")
                }
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                color: Theme.textMuted
            }
        }

        Divider { Layout.fillWidth: true }

        // Pinned Hardware Status Tile + Utility Actions
        ColumnLayout {
            Layout.fillWidth: true
            Layout.margins: Theme.s3
            spacing: Theme.s2

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: targetCol.implicitHeight + Theme.s2 * 2 + 2
                radius: Theme.radiusLg
                color: targetHover.hovered ? Theme.bgElevated : Theme.bgSurface
                border.color: root.probeObj.connected
                    ? Theme.alpha(root.probeObj.halted ? Theme.hueAmber : Theme.hueEmerald, 0.45)
                    : (targetHover.hovered ? Theme.borderStrong : Theme.borderSubtle)
                border.width: 1

                Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                HoverHandler { id: targetHover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.openProbeRequested() }

                ColumnLayout {
                    id: targetCol
                    anchors.fill: parent
                    anchors.margins: Theme.s2 + 2
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        StatusDot {
                            size: 7
                            color: root.probeObj.connected
                                ? (root.probeObj.halted ? Theme.hueAmber : Theme.hueEmerald)
                                : Theme.textMuted
                            pulsing: !!root.probeObj.connected && root.probeObj.halted === false
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.targetObj.device || qsTr("No Target MCU")
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textSm
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }

                        Icon {
                            name: Icons.chevronRight
                            size: 13
                            color: targetHover.hovered ? Theme.accent : Theme.textMuted
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: {
                            if (!root.probeObj.connected) return qsTr("SWD Disconnected · Open Probe")
                            var st = root.probeObj.halted ? qsTr("Halted") : qsTr("Running")
                            return (root.probeObj.backend || "SWD").toUpperCase() + " · " + st
                        }
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        color: Theme.textMuted
                        elide: Text.ElideRight
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.s1 + 2

                Rectangle {
                    id: settingsBtn
                    Layout.fillWidth: true
                    implicitHeight: 32
                    radius: Theme.radiusMd + 1
                    readonly property bool isActive: root.activePage === 4
                    color: isActive ? Theme.bgActive : (settingsBtnHover.hovered ? Theme.bgHover : "transparent")
                    border.color: isActive ? Theme.alpha(Theme.accent, 0.45) : "transparent"
                    border.width: 1

                    Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                    HoverHandler { id: settingsBtnHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: root.openSettingsRequested() }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.s2 + 2
                        anchors.rightMargin: Theme.s2 + 2
                        spacing: Theme.s2

                        Icon {
                            name: Icons.settings
                            size: 14
                            color: settingsBtn.isActive ? Theme.accent : Theme.textSecondary
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Settings")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            font.weight: settingsBtn.isActive ? Theme.weightSemiBold : Theme.weightMedium
                            color: settingsBtn.isActive ? Theme.textPrimary : Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    AppToolTip {
                        visible: settingsBtnHover.hovered
                        text: qsTr("Settings")
                        shortcut: "Ctrl+,"
                    }
                }

                IconButton {
                    buttonSize: 32
                    iconSize: 15
                    iconName: Theme.isDark ? Icons.sun : Icons.moon
                    tooltipText: Theme.isDark ? qsTr("Switch to Rhine Light Theme") : qsTr("Switch to Lone Trail Dark Theme")
                    onClicked: Settings.setTheme(Theme.isDark ? "light" : "dark")
                }

                IconButton {
                    buttonSize: 32
                    iconSize: 15
                    iconName: Icons.keyRound
                    iconColor: License.status === "active"
                        ? Theme.hueEmerald
                        : (License.status === "expired" ? Theme.hueRose : Theme.hueAmber)
                    tooltipText: {
                        if (License.status === "active") return qsTr("License: %1").arg(License.tier || qsTr("Pro"))
                        if (License.status === "expired") return qsTr("License Expired — Click to Activate")
                        return qsTr("Trial · %1 days left").arg(License.trialDaysRemaining || 0)
                    }
                    onClicked: root.openLicenseRequested()
                }
            }
        }
    }
}
