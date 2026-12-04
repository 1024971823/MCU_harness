pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    signal sessionOpened()
    signal toastRequested(string msg, string level)

    property string searchText: ""
    property string archiveFilter: "all" // "all" | "active" | "pinned" | "archived"
    property string selectedTag: ""

    readonly property var presetTags: ["HardFault", "Bring-Up", "DMA", "RTOS", "HIL", "Verified"]

    property int _sessRev: 0
    Item {
        visible: false
        Repeater {
            id: tagCollectorProxy
            model: Workbench.sessionsModel
            onCountChanged: root._sessRev++
            delegate: Item {
                required property var tags
            }
        }
    }
    Connections {
        target: Workbench.sessionsModel
        function onDataChanged() { root._sessRev++ }
        function onModelReset() { root._sessRev++ }
        function onRowsInserted() { root._sessRev++ }
        function onRowsRemoved() { root._sessRev++ }
    }

    readonly property var availableFilterTags: {
        var rev = root._sessRev
        void(rev)
        var seen = {}
        var out = []
        for (var i = 0; i < tagCollectorProxy.count; ++i) {
            var it = tagCollectorProxy.itemAt(i)
            if (!it) continue
            var list = it["tags"] || []
            for (var j = 0; j < list.length; ++j) {
                var t = String(list[j] || "").trim()
                if (t.length > 0 && !seen[t]) {
                    seen[t] = true
                    out.push(t)
                }
            }
        }
        return out
    }

    ColumnLayout {
        anchors.fill: parent

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.topMargin: Theme.s6
                anchors.bottomMargin: Theme.s6
                width: Math.min(parent.width - Theme.s6 * 2, 920)
                spacing: Theme.s4

                // Clean Header
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s3

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Text {
                            text: qsTr("Session Archive")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textXl
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                        }

                        Text {
                            text: qsTr("Pin important runs, organize by tag, or archive completed sessions")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Icons.refresh
                        text: qsTr("Refresh")
                        onClicked: Workbench.refreshSessions()
                    }

                    GradientButton {
                        buttonSize: "sm"
                        iconName: Icons.squarePen
                        text: qsTr("New Thread")
                        onClicked: {
                            Workbench.newSession()
                            root.sessionOpened()
                        }
                    }
                }

                // Search & Filter Bar
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    SearchField {
                        Layout.fillWidth: true
                        placeholderText: qsTr("Search sessions by ID, title, preview, or tag...")
                        text: root.searchText
                        onTextEdited: root.searchText = text
                        onCleared: root.searchText = ""
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        Repeater {
                            model: [
                                { id: "all",      label: qsTr("All") },
                                { id: "active",   label: qsTr("In Progress") },
                                { id: "pinned",   label: qsTr("Pinned") },
                                { id: "archived", label: qsTr("Archived") }
                            ]

                            delegate: Chip {
                                id: stChip
                                required property var modelData
                                text: modelData.label
                                hue: Theme.accent
                                checkable: false
                                active: root.archiveFilter === modelData.id
                                onClicked: root.archiveFilter = stChip.modelData.id
                            }
                        }

                        Divider {
                            visible: root.availableFilterTags.length > 0
                            orientation: Qt.Vertical
                            height: 24
                        }

                        Repeater {
                            model: root.availableFilterTags

                            delegate: Chip {
                                id: tgFilterChip
                                required property string modelData
                                text: "#" + modelData
                                hue: Theme.hueCyan
                                monospace: true
                                checkable: false
                                active: root.selectedTag === modelData
                                onClicked: {
                                    root.selectedTag = (root.selectedTag === tgFilterChip.modelData) ? "" : tgFilterChip.modelData
                                }
                            }
                        }
                    }
                }

                // Sessions List
                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    EmptyState {
                        visible: sessList.count === 0
                        anchors.fill: parent
                        iconName: Icons.history
                        title: qsTr("No Saved Sessions")
                        description: qsTr("Start an Agent conversation to persist messages, thinking traces, tool calls, and hardware telemetry.")
                        actionText: qsTr("Start New Thread")
                        actionIcon: Icons.squarePen
                        onActionTriggered: {
                            Workbench.newSession()
                            root.sessionOpened()
                        }
                    }

                    ListView {
                        id: sessList
                        visible: count > 0
                        anchors.fill: parent
                        spacing: Theme.s2
                        clip: true
                        model: Workbench.sessionsModel
                        ScrollBar.vertical: AppScrollBar {}

                        delegate: Rectangle {
                            id: sessRow
                            required property string sessionId
                            required property string preview
                            required property int messageCount
                            required property string relativeTime
                            required property string updatedAtText
                            required property bool isCurrent
                            required property string title
                            required property bool archived
                            required property bool pinned
                            required property var tags

                            readonly property string displayTitle: (title && title.length > 0)
                                ? title
                                : (preview.length > 0 ? preview : qsTr("Untitled Session"))

                            readonly property bool matches: {
                                if (root.archiveFilter === "active" && archived) return false
                                if (root.archiveFilter === "pinned" && (archived || !pinned)) return false
                                if (root.archiveFilter === "archived" && !archived) return false
                                var tgList = tags || []
                                if (root.selectedTag.length > 0 && tgList.indexOf(root.selectedTag) === -1) return false

                                var q = root.searchText.trim().toLowerCase()
                                if (q.length === 0) return true
                                return sessionId.toLowerCase().indexOf(q) !== -1
                                    || preview.toLowerCase().indexOf(q) !== -1
                                    || (title || "").toLowerCase().indexOf(q) !== -1
                                    || tgList.join(" ").toLowerCase().indexOf(q) !== -1
                            }

                            visible: matches
                            width: sessList.width
                            height: visible ? rowLayout.implicitHeight + Theme.s3 * 2 + 4 : 0
                            radius: Theme.radiusLg
                            opacity: archived && !rowHover.containsMouse ? 0.72 : 1.0
                            color: rowHover.containsMouse ? Theme.bgElevated : Theme.bgSurface
                            border.color: sessRow.isCurrent
                                ? Theme.alpha(Theme.accent, 0.55)
                                : (rowHover.containsMouse ? Theme.borderStrong : Theme.border)
                            border.width: 1

                            Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                            Behavior on border.color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                            MouseArea {
                                id: rowHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (!sessRow.isCurrent) Workbench.loadSession(sessRow.sessionId)
                                    root.sessionOpened()
                                }
                            }

                            RowLayout {
                                id: rowLayout
                                anchors.fill: parent
                                anchors.margins: Theme.s3 + 2
                                spacing: Theme.s3

                                StatusDot {
                                    size: 7
                                    color: sessRow.isCurrent
                                        ? Theme.accent
                                        : (sessRow.pinned ? Theme.accent : (sessRow.archived ? Theme.textMuted : Theme.hueEmerald))
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 3

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: sessRow.displayTitle
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textMd
                                            font.weight: sessRow.isCurrent || sessRow.pinned ? Theme.weightSemiBold : Theme.weightMedium
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }

                                        Badge {
                                            visible: sessRow.isCurrent
                                            text: qsTr("Current")
                                            variant: "accent"
                                            compact: true
                                        }

                                        Badge {
                                            visible: sessRow.archived
                                            text: qsTr("Archived")
                                            variant: "neutral"
                                            compact: true
                                        }

                                        Text {
                                            text: sessRow.relativeTime
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textMuted
                                        }
                                    }

                                    Text {
                                        visible: sessRow.title.length > 0 && sessRow.preview.length > 0 && sessRow.preview !== sessRow.title
                                        Layout.fillWidth: true
                                        text: sessRow.preview
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        elide: Text.ElideRight
                                    }

                                    Flow {
                                        visible: (sessRow.tags && sessRow.tags.length > 0) || true
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Repeater {
                                            model: sessRow.tags || []

                                            delegate: Text {
                                                id: tgTxt
                                                required property string modelData
                                                text: "#" + modelData
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textXs
                                                color: Theme.hueCyan

                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        var next = (sessRow.tags || []).slice()
                                                        var idx = next.indexOf(tgTxt.modelData)
                                                        if (idx >= 0) next.splice(idx, 1)
                                                        Workbench.setSessionTags(sessRow.sessionId, next)
                                                    }
                                                }
                                            }
                                        }

                                        Text {
                                            text: qsTr("%1 turns · %2")
                                                .arg(sessRow.messageCount)
                                                .arg(sessRow.updatedAtText.length > 0 ? sessRow.updatedAtText : sessRow.sessionId)
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textMuted
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Theme.s1

                                    IconButton {
                                        buttonSize: 28
                                        iconSize: 14
                                        iconName: Icons.pin
                                        active: sessRow.pinned
                                        iconColor: sessRow.pinned ? Theme.accent : Theme.textSecondary
                                        tooltipText: sessRow.pinned ? qsTr("Unpin session") : qsTr("Pin session")
                                        onClicked: {
                                            var nextPin = !sessRow.pinned
                                            Workbench.setSessionPinned(sessRow.sessionId, nextPin)
                                            root.toastRequested(nextPin ? qsTr("Session pinned") : qsTr("Session unpinned"), "info")
                                        }
                                    }

                                    IconButton {
                                        id: tagBtn
                                        buttonSize: 28
                                        iconSize: 14
                                        iconName: Icons.hash
                                        active: tagPopup.opened
                                        iconColor: (sessRow.tags && sessRow.tags.length > 0) ? Theme.hueCyan : Theme.textSecondary
                                        tooltipText: qsTr("Add tag / rename mark")
                                        onClicked: {
                                            renameField.text = sessRow.title || ""
                                            customTagField.text = ""
                                            tagPopup.open()
                                        }

                                        Popup {
                                            id: tagPopup
                                            x: tagBtn.width - width
                                            y: tagBtn.height + 6
                                            width: 280
                                            padding: Theme.s3
                                            closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

                                            background: Rectangle {
                                                radius: Theme.radiusLg
                                                color: Theme.bgSurface
                                                border.color: Theme.border
                                                border.width: 1
                                            }

                                            contentItem: ColumnLayout {
                                                spacing: Theme.s2

                                                Text {
                                                    text: qsTr("Rename & tag session")
                                                    font.family: Theme.fontSans
                                                    font.pixelSize: Theme.textXs
                                                    font.weight: Theme.weightSemiBold
                                                    color: Theme.textSecondary
                                                }

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: Theme.s1 + 2

                                                    AppTextField {
                                                        id: renameField
                                                        Layout.fillWidth: true
                                                        placeholderText: qsTr("Custom title...")
                                                        onAccepted: {
                                                            Workbench.renameSession(sessRow.sessionId, renameField.text)
                                                            root.toastRequested(qsTr("Session title updated"), "success")
                                                        }
                                                    }

                                                    AppButton {
                                                        buttonSize: "sm"
                                                        variant: "secondary"
                                                        text: qsTr("Save")
                                                        onClicked: {
                                                            Workbench.renameSession(sessRow.sessionId, renameField.text)
                                                            root.toastRequested(qsTr("Session title updated"), "success")
                                                        }
                                                    }
                                                }

                                                Divider { Layout.fillWidth: true }

                                                Text {
                                                    text: qsTr("Quick Tags")
                                                    font.family: Theme.fontSans
                                                    font.pixelSize: Theme.textXs
                                                    font.weight: Theme.weightMedium
                                                    color: Theme.textSecondary
                                                }

                                                Flow {
                                                    Layout.fillWidth: true
                                                    spacing: Theme.s1 + 2

                                                    Repeater {
                                                        model: root.presetTags

                                                        delegate: Chip {
                                                            id: pTagChip
                                                            required property string modelData
                                                            readonly property bool hasTag: (sessRow.tags || []).indexOf(modelData) >= 0
                                                            text: modelData
                                                            hue: Theme.hueCyan
                                                            checkable: false
                                                            active: hasTag
                                                            onClicked: {
                                                                var cur = (sessRow.tags || []).slice()
                                                                var idx = cur.indexOf(pTagChip.modelData)
                                                                if (idx >= 0) cur.splice(idx, 1)
                                                                else cur.push(pTagChip.modelData)
                                                                Workbench.setSessionTags(sessRow.sessionId, cur)
                                                            }
                                                        }
                                                    }
                                                }

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: Theme.s1 + 2

                                                    AppTextField {
                                                        id: customTagField
                                                        Layout.fillWidth: true
                                                        placeholderText: qsTr("New tag...")
                                                        onAccepted: {
                                                            var t = customTagField.text.trim()
                                                            if (t.length === 0) return
                                                            var cur = (sessRow.tags || []).slice()
                                                            if (cur.indexOf(t) === -1) cur.push(t)
                                                            Workbench.setSessionTags(sessRow.sessionId, cur)
                                                            customTagField.text = ""
                                                        }
                                                    }

                                                    AppButton {
                                                        buttonSize: "sm"
                                                        variant: "primary"
                                                        text: qsTr("Add")
                                                        enabled: customTagField.text.trim().length > 0
                                                        onClicked: {
                                                            var t = customTagField.text.trim()
                                                            var cur = (sessRow.tags || []).slice()
                                                            if (cur.indexOf(t) === -1) cur.push(t)
                                                            Workbench.setSessionTags(sessRow.sessionId, cur)
                                                            customTagField.text = ""
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    IconButton {
                                        buttonSize: 28
                                        iconSize: 14
                                        iconName: sessRow.archived ? Icons.rotateCcw : Icons.box
                                        iconColor: sessRow.archived ? Theme.hueEmerald : Theme.textSecondary
                                        tooltipText: sessRow.archived ? qsTr("Restore from archive") : qsTr("Archive session")
                                        onClicked: {
                                            var nextArc = !sessRow.archived
                                            Workbench.setSessionArchived(sessRow.sessionId, nextArc)
                                            root.toastRequested(nextArc ? qsTr("Session archived") : qsTr("Session restored"), "info")
                                        }
                                    }

                                    IconButton {
                                        buttonSize: 28
                                        iconSize: 14
                                        iconName: Icons.trash
                                        danger: true
                                        tooltipText: qsTr("Delete session permanently")
                                        onClicked: {
                                            Workbench.deleteSession(sessRow.sessionId)
                                            root.toastRequested(qsTr("Session deleted"), "warning")
                                        }
                                    }

                                    AppButton {
                                        buttonSize: "sm"
                                        variant: sessRow.isCurrent ? "secondary" : "primary"
                                        iconName: Icons.folderOpen
                                        text: sessRow.isCurrent ? qsTr("Resume") : qsTr("Open")
                                        onClicked: {
                                            if (!sessRow.isCurrent) Workbench.loadSession(sessRow.sessionId)
                                            root.sessionOpened()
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
