pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"
import "../chat"

Item {
    id: root

    signal openSettingsRequested(string section)
    signal openApprovalRequested()
    signal openPluginRequested(string pluginId)
    signal openAiConnectRequested(string tab, string reason)

    property bool stickToBottom: true
    property string viewMode: "chat" // "chat" | "stacks" | "tasks" | "flow"
    readonly property alias changesDrawer: changesDrawerDlg

    readonly property var targetObj: Workbench.target || ({})
    readonly property var probeObj: Workbench.probe || ({})
    readonly property int taskCount: Workbench.rtosTasksModel ? Workbench.rtosTasksModel.count : 0
    readonly property int hazardCount: Workbench.rtosHazardsModel ? Workbench.rtosHazardsModel.count : 0

    onViewModeChanged: {
        if (Theme.animationsEnabled) {
            modeFadeAnim.restart()
        }
        if (viewMode === "chat" && stickToBottom) {
            Qt.callLater(scrollToBottom)
        }
    }

    function focusComposer() {
        viewMode = "chat"
        composer.focusInput()
    }

    function insertSkill(cmd) {
        viewMode = "chat"
        composer.insertSkill(cmd)
    }

    function sendCurrentPrompt() {
        composer.sendCurrent()
    }

    // Track last message kind and last assistant answer / running tool rows without brittle role math
    readonly property int messageCount: Workbench.messagesModel ? Workbench.messagesModel.count : 0

    property int _lastAssistantRow: -1
    property int _lastRunningToolRow: -1
    property int _lastTurnStartRow: -1
    property string _lastEntryKind: ""
    property bool _programmaticScroll: false

    function scrollToBottom() {
        if (!root.stickToBottom || root.messageCount === 0) return
        var maxY = Math.max(0, timelineFlick.contentHeight - timelineFlick.height)
        if (Math.abs(timelineFlick.contentY - maxY) > 0.5) {
            root._programmaticScroll = true
            timelineFlick.contentY = maxY
            root._programmaticScroll = false
        }
    }

    function refreshModelMarkers() {
        var m = Workbench.messagesModel
        if (!m || m.count === 0) {
            _lastAssistantRow = -1
            _lastRunningToolRow = -1
            _lastTurnStartRow = -1
            _lastEntryKind = ""
            return
        }
        var lastAsst = -1
        var lastRun = -1
        var lastTurnStart = -1
        var lastKind = ""
        for (var i = 0; i < msgRepeater.count; ++i) {
            var it = msgRepeater.itemAt(i)
            if (it) {
                var k = it["kind"]
                if (k !== undefined) {
                    if (i === msgRepeater.count - 1) lastKind = k
                    if (k === "assistant") lastAsst = i
                    if (k === "tool_call" && it["status"] === "running") lastRun = i
                    if (it["isAssistantBlock"] && it["groupStart"]) lastTurnStart = i
                }
            }
        }
        _lastAssistantRow = lastAsst
        _lastRunningToolRow = lastRun
        _lastTurnStartRow = lastTurnStart
        if (lastKind.length > 0) _lastEntryKind = lastKind
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Top Alerts / Banners
        ColumnLayout {
            id: alertsCol
            visible: engineErrorBanner.visible || pendingApprovalBanner.visible
            Layout.fillWidth: true
            Layout.fillHeight: false
            Layout.preferredHeight: visible ? implicitHeight : 0
            spacing: 0

            Rectangle {
                id: engineErrorBanner
                visible: Workbench.engineStatus === "error"
                Layout.fillWidth: true
                Layout.preferredHeight: visible ? 38 : 0
                color: Theme.dangerSubtle

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.s4
                    anchors.rightMargin: Theme.s4
                    spacing: Theme.s2

                    Icon { name: Icons.circleAlert; size: 15; color: Theme.danger }

                    Text {
                        Layout.fillWidth: true
                        text: Workbench.engineError
                            ? qsTr("Backend engine offline: %1").arg(Workbench.engineError)
                            : qsTr("Backend engine offline.")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textSm
                        color: Theme.textPrimary
                        elide: Text.ElideRight
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Icons.rotateCcw
                        text: qsTr("Restart Engine")
                        onClicked: Workbench.restartEngine()
                    }
                }
            }

            Rectangle {
                id: pendingApprovalBanner
                visible: (Workbench.pendingApprovalsCount || 0) > 0
                Layout.fillWidth: true
                Layout.preferredHeight: visible ? 40 : 0
                color: Theme.warningSubtle

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.s4
                    anchors.rightMargin: Theme.s4
                    spacing: Theme.s2

                    Icon { name: Icons.shieldAlert; size: 15; color: Theme.warning }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Hardware Safety Interlock paused execution (%1 pending approval).").arg(Workbench.pendingApprovalsCount || 0)
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textSm
                        font.weight: Theme.weightMedium
                        color: Theme.textPrimary
                        elide: Text.ElideRight
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: "danger"
                        iconName: Icons.shieldAlert
                        text: qsTr("Review Approval")
                        onClicked: root.openApprovalRequested()
                    }
                }
            }
        }

        // Main Content Area (Chat OR Live Project Visualization)
        Item {
            id: mainContentArea
            Layout.fillWidth: true
            Layout.fillHeight: true
            transform: Translate { id: modeTranslate; y: 0 }

            ParallelAnimation {
                id: modeFadeAnim
                NumberAnimation { target: mainContentArea; property: "opacity"; from: 0.72; to: 1.0; duration: 180; easing.type: Theme.easingType }
                NumberAnimation { target: modeTranslate; property: "y"; from: 6; to: 0; duration: 180; easing.type: Theme.easingType }
            }

            ProjectTelemetryView {
                anchors.fill: parent
                visible: root.viewMode !== "chat"
                section: root.viewMode !== "chat" ? root.viewMode : "stacks"
                onOpenPluginRequested: function(pluginId) {
                    root.openPluginRequested(pluginId)
                }
                onAskAgentRequested: function(prompt) {
                    root.viewMode = "chat"
                    composer.text = prompt
                    composer.focusInput()
                }
            }

            ChatEmptyState {
                anchors.fill: parent
                visible: root.viewMode === "chat" && root.messageCount === 0
                onSkillClicked: function(cmd) {
                    root.insertSkill(cmd)
                }
                onConnectApiRequested: root.openAiConnectRequested("api", "")
                onSignInRequested: root.openAiConnectRequested("account", "")
                onUseMockRequested: Workbench.applyModelConfig("mock", "mock-model", "", "", false, "openai", "")
                onOpenModelSettingsRequested: root.openSettingsRequested("model")
                onOpenPluginRequested: function(pluginId) {
                    root.openPluginRequested(pluginId)
                }
            }

            Flickable {
                id: timelineFlick
                visible: root.viewMode === "chat" && root.messageCount > 0
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width - Theme.s6 * 2, Theme.chatMaxWidth)
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                contentWidth: width
                contentHeight: timelineCol.height
                ScrollBar.vertical: AppScrollBar { id: timelineScrollBar }

                onContentYChanged: {
                    if (root._programmaticScroll) return
                    if (atYEnd) {
                        root.stickToBottom = true
                    } else if (contentY < Math.max(0, contentHeight - height) - 2) {
                        root.stickToBottom = false
                    }
                }
                onMovementEnded: {
                    if (atYEnd) root.stickToBottom = true
                }
                onContentHeightChanged: Qt.callLater(root.scrollToBottom)
                onHeightChanged: Qt.callLater(root.scrollToBottom)

                Column {
                    id: timelineCol
                    width: timelineFlick.width
                    topPadding: Theme.s4
                    bottomPadding: Theme.s5
                    spacing: 0

                    Repeater {
                        id: msgRepeater
                        model: Workbench.messagesModel

                        onCountChanged: {
                            if (count === 0) {
                                root._lastAssistantRow = -1
                                root._lastRunningToolRow = -1
                                root._lastTurnStartRow = -1
                                root._lastEntryKind = ""
                                root.stickToBottom = true
                            } else {
                                Qt.callLater(root.refreshModelMarkers)
                                Qt.callLater(root.scrollToBottom)
                            }
                        }

                        delegate: Item {
                            id: msgDelegate
                            required property int index
                            required property string kind
                            required property string text
                            required property bool streaming
                            required property string toolCallId
                            required property string toolName
                            required property string toolTitle
                            required property string toolIcon
                            required property string riskLevel
                            required property string argsJson
                            required property string resultJson
                            required property string summary
                            required property string status
                            required property string level
                            required property string timestamp
                            required property real durationMs
                            required property real startedMs
                            required property bool expanded
                            required property bool groupStart
                            required property bool groupEnd
                            required property var attachments

                            readonly property bool isAssistantBlock: kind !== "user" && kind !== "notice"
                            readonly property int topPad: {
                                if (kind === "user" || kind === "notice") return index === 0 ? Theme.s2 : Theme.s4
                                return groupStart ? (index === 0 ? Theme.s2 : Theme.s4) : Theme.s1 + 2
                            }
                            readonly property int bottomPad: {
                                if (kind === "user" || kind === "notice") return Theme.s2
                                return groupEnd ? Theme.s3 : Theme.s1 + 2
                            }

                            readonly property real activeBlockHeight: {
                                if (kind === "user") return userBubble.implicitHeight
                                if (kind === "thinking") return thinkingBlock.implicitHeight
                                if (kind === "tool_call" || kind === "tool_result") return toolStep.implicitHeight
                                if (kind === "assistant") return answerBlock.implicitHeight
                                if (kind === "notice") return noticeRow.implicitHeight
                                return 0
                            }

                            width: timelineCol.width
                            height: activeBlockHeight + topPad + bottomPad

                            Component.onCompleted: Qt.callLater(root.refreshModelMarkers)
                            onKindChanged: Qt.callLater(root.refreshModelMarkers)
                            onStatusChanged: Qt.callLater(root.refreshModelMarkers)

                            UserBubble {
                                id: userBubble
                                visible: msgDelegate.kind === "user"
                                anchors.left: parent.left
                                anchors.right: parent.right
                                y: msgDelegate.topPad
                                height: implicitHeight
                                text: msgDelegate.text
                                timestamp: msgDelegate.timestamp
                                attachments: msgDelegate.attachments
                            }

                            ThinkingBlock {
                                id: thinkingBlock
                                visible: msgDelegate.kind === "thinking"
                                anchors.left: parent.left
                                anchors.right: parent.right
                                y: msgDelegate.topPad
                                height: implicitHeight
                                rowIndex: msgDelegate.index
                                text: msgDelegate.text
                                streaming: msgDelegate.streaming
                                expanded: msgDelegate.expanded
                                durationMs: msgDelegate.durationMs
                                startedMs: msgDelegate.startedMs
                            }

                            ToolStep {
                                id: toolStep
                                visible: msgDelegate.kind === "tool_call" || msgDelegate.kind === "tool_result"
                                anchors.left: parent.left
                                anchors.right: parent.right
                                y: msgDelegate.topPad
                                height: implicitHeight
                                rowIndex: msgDelegate.index
                                kind: msgDelegate.kind
                                toolCallId: msgDelegate.toolCallId
                                toolName: msgDelegate.toolName
                                toolTitle: msgDelegate.toolTitle
                                toolIcon: msgDelegate.toolIcon
                                riskLevel: msgDelegate.riskLevel
                                argsJson: msgDelegate.argsJson
                                resultJson: msgDelegate.resultJson
                                summary: msgDelegate.summary
                                status: msgDelegate.status
                                durationMs: msgDelegate.durationMs
                                startedMs: msgDelegate.startedMs
                                expanded: msgDelegate.expanded
                                isLastRunning: msgDelegate.index === root._lastRunningToolRow
                                onReviewApprovalRequested: root.openApprovalRequested()
                            }

                            AnswerBlock {
                                id: answerBlock
                                visible: msgDelegate.kind === "assistant"
                                anchors.left: parent.left
                                anchors.right: parent.right
                                y: msgDelegate.topPad
                                height: implicitHeight
                                text: msgDelegate.text
                                streaming: msgDelegate.streaming
                                timestamp: msgDelegate.timestamp
                                isLastAssistantAnswer: msgDelegate.index === root._lastAssistantRow
                            }

                            NoticeRow {
                                id: noticeRow
                                visible: msgDelegate.kind === "notice"
                                anchors.left: parent.left
                                anchors.right: parent.right
                                y: msgDelegate.topPad
                                height: implicitHeight
                                level: msgDelegate.level
                                text: msgDelegate.text
                                timestamp: msgDelegate.timestamp
                            }
                        }
                    }

                    Item {
                        id: pendingFooter
                        width: timelineCol.width
                        readonly property bool showPending: Workbench.turnRunning && Workbench.agentPhase === "waiting" && (root._lastEntryKind === "user" || root._lastEntryKind === "tool_call" || root._lastEntryKind === "tool_result")
                        height: showPending ? pendingRow.implicitHeight + Theme.s4 : 0
                        visible: showPending

                        property real _nowMs: Date.now()
                        readonly property string elapsedLabel: {
                            var started = Workbench.turnStartedMs || 0
                            var ms = started > 0 ? Math.max(0, _nowMs - started) : 0
                            return (ms / 1000.0).toFixed(1) + "s"
                        }

                        Component.onCompleted: _nowMs = Date.now()
                        onShowPendingChanged: {
                            if (showPending) _nowMs = Date.now()
                        }

                        Timer {
                            interval: 100
                            repeat: true
                            running: pendingFooter.showPending && pendingFooter.visible && !AppInfo.screenshotMode
                            onTriggered: pendingFooter._nowMs = Date.now()
                        }

                        RowLayout {
                            id: pendingRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.topMargin: Theme.s3
                            spacing: Theme.s2

                            ShimmerText {
                                text: qsTr("Deep thinking…")
                                active: pendingFooter.showPending
                                fontSize: Theme.textBase
                                fontWeight: Theme.weightMedium
                                baseColor: Theme.textSecondary
                                highlightColor: Theme.textPrimary
                            }

                            Text {
                                text: pendingFooter.elapsedLabel
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textSm
                                color: Theme.textMuted
                            }

                            Item { Layout.fillWidth: true }
                        }
                    }
                }
            }

            // Floating round Jump-to-latest button when scrolled up
            Rectangle {
                id: jumpBtn
                visible: root.viewMode === "chat" && root.messageCount > 0 && !timelineFlick.atYEnd && !root.stickToBottom
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Theme.s3
                width: 36
                height: 36
                radius: 18
                color: jumpHover.hovered ? Theme.bgHover : Theme.bgElevated
                border.color: jumpHover.hovered ? Theme.accent : Theme.borderStrong
                border.width: 1

                Behavior on color {
                    ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
                }
                Behavior on border.color {
                    ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
                }

                HoverHandler {
                    id: jumpHover
                    cursorShape: Qt.PointingHandCursor
                }
                TapHandler {
                    onTapped: {
                        root.stickToBottom = true
                        root.scrollToBottom()
                    }
                }

                Icon {
                    anchors.centerIn: parent
                    name: Icons.arrowDown
                    size: 16
                    color: jumpHover.hovered ? Theme.accent : Theme.textPrimary
                }

                AppToolTip {
                    visible: jumpHover.hovered
                    text: qsTr("Jump to latest")
                }
            }
        }

        // Bottom Dock: ActivityPill + Composer (centered identically to timelineList)
        Item {
            visible: root.viewMode === "chat"
            Layout.fillWidth: true
            Layout.fillHeight: false
            implicitHeight: visible ? (bottomDock.implicitHeight + Theme.s2 + Theme.s4) : 0

            ColumnLayout {
                id: bottomDock
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: Theme.s2
                width: Math.min(parent.width - Theme.s6 * 2, Theme.chatMaxWidth)
                spacing: Theme.s2

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.maximumWidth: bottomDock.width
                    spacing: Theme.s2

                    ActivityPill {
                        id: activityPill
                        onReviewApprovalRequested: root.openApprovalRequested()
                    }

                    Rectangle {
                        id: changesPill
                        visible: (Workbench.workspaceChangesCount || 0) > 0
                        implicitWidth: changesRow.implicitWidth + Theme.s3 * 2
                        implicitHeight: 30
                        radius: Theme.radiusPill
                        color: changesHover.hovered ? Theme.bgHover : Theme.bgSurface
                        border.color: changesHover.hovered ? Theme.accent : Theme.alpha(Theme.accent, 0.45)
                        border.width: 1

                        HoverHandler {
                            id: changesHover
                            cursorShape: Qt.PointingHandCursor
                        }
                        TapHandler {
                            onTapped: changesDrawerDlg.open()
                        }

                        RowLayout {
                            id: changesRow
                            anchors.centerIn: parent
                            spacing: Theme.s1 + 2

                            Icon {
                                name: Icons.fileDiff
                                size: 13
                                color: Theme.accent
                            }
                            Text {
                                text: qsTr("%1 file(s) modified · Review Diff").arg(Workbench.workspaceChangesCount || 0)
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                font.weight: Theme.weightMedium
                                color: Theme.textPrimary
                            }
                            Icon {
                                name: Icons.chevronRight
                                size: 12
                                color: Theme.textMuted
                            }
                        }
                    }
                }

                Composer {
                    id: composer
                    Layout.fillWidth: true
                    onSendRequested: function(promptText, attachments) {
                        root.stickToBottom = true
                        Workbench.sendMessage(promptText, attachments)
                    }
                    onOpenSettingsRequested: function(section) {
                        root.openSettingsRequested(section)
                    }
                    onOpenAiConnectRequested: function(tab) {
                        root.openAiConnectRequested(tab, "")
                    }
                }
            }
        }
    }

    ChangesDrawer {
        id: changesDrawerDlg
    }
}
