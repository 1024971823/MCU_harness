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

    // Collect distinct tags across all sessions + presets for filtering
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
                width: Math.min(parent.width - Theme.s6 * 2, 1020)
                spacing: Theme.s4

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s3

                    IconChip {
                        icon: Icons.history
                        hue: Theme.accent
                        size: 38
                        iconSize: 19
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Text {
                            text: "SEC-04 // SESSION ARCHIVE"
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            font.weight: Theme.weightBold
                            color: Theme.accent
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Conversation Archive & Marks")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textXl
                            font.weight: Theme.weightBold
                            color: Theme.textPrimary
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Pin, tag, rename, archive, or resume engineering sessions under .mcu-harness/sessions/")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            color: Theme.textSecondary
                            wrapMode: Text.WordWrap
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
                        text: qsTr("New thread")
                        shortcutText: "Ctrl+N"
                        onClicked: {
                            Workbench.newSession()
                            root.sessionOpened()
                        }
                    }
                }

                // Search + Archive Status Chips + Tag Filter Chips
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s3

                        SearchField {
                            Layout.fillWidth: true
                            placeholderText: qsTr("Search sessions by ID, title, preview, or tag...")
                            text: root.searchText
                            onTextEdited: root.searchText = text
                            onCleared: root.searchText = ""
                        }
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        Repeater {
                            model: [
                                { id: "all",      label: qsTr("All"),      hue: Theme.hueIndigo },
                                { id: "active",   label: qsTr("Active"),   hue: Theme.hueEmerald },
                                { id: "pinned",   label: qsTr("Pinned"),   hue: Theme.accent },
                                { id: "archived", label: qsTr("Archived"), hue: Theme.hueSlate }
                            ]

                            delegate: Chip {
                                id: stChip
                                required property var modelData
                                text: modelData.label
                                hue: modelData.hue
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
                        spacing: Theme.s2 + 2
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
                            height: visible ? rowLayout.implicitHeight + Theme.s4 * 2 : 0
                            radius: Theme.radiusLg + 2
                            opacity: archived && !rowHover.containsMouse ? 0.80 : 1.0
                            color: sessRow.isCurrent
                                ? Theme.alpha(Theme.accent, Theme.isDark ? 0.12 : 0.08)
                                : (rowHover.containsMouse ? Theme.bgHover : Theme.bgSurface)
                            border.color: sessRow.isCurrent
                                ? Theme.alpha(Theme.accent, 0.55)
                                : (sessRow.pinned ? Theme.alpha(Theme.accent, 0.32) : (rowHover.containsMouse ? Theme.borderStrong : Theme.borderSubtle))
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

                            // Active or Pinned indicator bar
                            Rectangle {
                                visible: sessRow.isCurrent || sessRow.pinned
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.margins: Theme.s2
                                width: 3
                                radius: 2
                                color: sessRow.isCurrent ? Theme.accent : Theme.hueAmber
                            }

                            RowLayout {
                                id: rowLayout
                                anchors.fill: parent
                                anchors.margins: Theme.s4
                                anchors.leftMargin: (sessRow.isCurrent || sessRow.pinned) ? Theme.s4 + 4 : Theme.s4
                                spacing: Theme.s3

                                IconChip {
                                    icon: sessRow.pinned ? Icons.pin : (sessRow.archived ? Icons.box : Icons.messageSquare)
                                    hue: sessRow.isCurrent ? Theme.accent : (sessRow.pinned ? Theme.hueAmber : (sessRow.archived ? Theme.hueSlate : Theme.hueIndigo))
                                    size: 38
                                    iconSize: 18
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 5

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: sessRow.displayTitle
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textMd
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }

                                        Pill {
                                            visible: sessRow.isCurrent
                                            dot: true
                                            hue: Theme.accent
                                            text: qsTr("Active")
                                            compact: true
                                        }

                                        Pill {
                                            visible: sessRow.pinned
                                            icon: Icons.pin
                                            hue: Theme.hueAmber
                                            text: qsTr("Pinned")
                                            compact: true
                                        }

                                        Pill {
                                            visible: sessRow.archived
                                            icon: Icons.box
                                            hue: Theme.hueSlate
                                            text: qsTr("Archived")
                                            compact: true
                                        }
                                    }

                                    // Tags strip + metadata
                                    Flow {
                                        Layout.fillWidth: true
                                        spacing: Theme.s1 + 2

                                        Repeater {
                                            model: sessRow.tags || []

                                            delegate: Rectangle {
                                                id: tgChip
                                                required property string modelData
                                                implicitWidth: tgRow.implicitWidth + Theme.s2
                                                implicitHeight: 20
                                                radius: Theme.radiusSm + 1
                                                color: Theme.alpha(Theme.hueCyan, Theme.isDark ? 0.14 : 0.10)
                                                border.color: Theme.alpha(Theme.hueCyan, 0.35)
                                                border.width: 1

                                                RowLayout {
                                                    id: tgRow
                                                    anchors.centerIn: parent
                                                    spacing: 4

                                                    Text {
                                                        text: "#" + tgChip.modelData
                                                        font.family: Theme.fontMono
                                                        font.pixelSize: 10
                                                        color: Theme.hueCyan
                                                    }

                                                    IconButton {
                                                        buttonSize: 14
                                                        iconSize: 9
                                                        iconName: Icons.close
                                                        tooltipText: qsTr("Remove tag")
                                                        onClicked: {
                                                            var next = []
                                                            var curList = sessRow.tags || []
                                                            for (var k = 0; k < curList.length; ++k) {
                                                                if (curList[k] !== tgChip.modelData) next.push(curList[k])
                                                            }
                                                            Workbench.setSessionTags(sessRow.sessionId, next)
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        Rectangle {
                                            implicitWidth: idTxt.implicitWidth + Theme.s2
                                            implicitHeight: 20
                                            radius: Theme.radiusSm
                                            color: Theme.bgElevated
                                            border.color: Theme.borderSubtle
                                            border.width: 1

                                            Text {
                                                id: idTxt
                                                anchors.centerIn: parent
                                                text: sessRow.sessionId
                                                font.family: Theme.fontMono
                                                font.pixelSize: 10
                                                color: Theme.textMuted
                                            }
                                        }

                                        Text {
                                            text: "·  " + qsTr("%1 messages").arg(sessRow.messageCount) + "  ·  " + sessRow.relativeTime + (sessRow.updatedAtText && sessRow.updatedAtText !== "-" ? (" (" + sessRow.updatedAtText + ")") : "")
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textMuted
                                        }
                                    }
                                }

                                // Mark / Tag / Archive / Delete / Open Action Controls
                                RowLayout {
                                    spacing: Theme.s1

                                    IconButton {
                                        buttonSize: 30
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
                                        buttonSize: 30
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
                                                    text: qsTr("RENAME & TAG SESSION")
                                                    font.family: Theme.fontMono
                                                    font.pixelSize: 10
                                                    font.weight: Theme.weightBold
                                                    color: Theme.textMuted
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
                                                    font.weight: Theme.weightSemiBold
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
                                        buttonSize: 30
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
                                        buttonSize: 30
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
