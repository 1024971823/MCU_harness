pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root

    signal sendRequested(string text, var attachments)
    signal openSettingsRequested(string section)
    signal openAiConnectRequested(string tab)

    property alias text: inputArea.text
    property var pendingAttachments: []
    property string _mentionQuery: ""
    property int _mentionStartPos: -1
    readonly property bool needsAiSetup: Workbench.engineStatus === "ready" && !Workbench.llmConfigured

    function focusInput() {
        inputArea.forceActiveFocus()
    }

    function insertSkill(cmd) {
        var c = String(cmd || "").trim()
        if (c.length === 0) return
        skillPicker.close()
        mentionPopup.close()
        inputArea.text = c + " "
        inputArea.cursorPosition = inputArea.text.length
        inputArea.forceActiveFocus()
    }

    function addAttachmentObj(att) {
        if (!att || !att.ok) return false
        var list = root.pendingAttachments ? root.pendingAttachments.slice() : []
        if (list.length >= 4) return false
        list.push(att)
        root.pendingAttachments = list
        return true
    }

    function removeAttachmentAt(idx) {
        var list = root.pendingAttachments ? root.pendingAttachments.slice() : []
        if (idx < 0 || idx >= list.length) return
        list.splice(idx, 1)
        root.pendingAttachments = list
    }

    function detectAtMentionToken() {
        var txt = inputArea.text || ""
        var pos = inputArea.cursorPosition
        if (pos < 0 || pos > txt.length) pos = txt.length
        var before = txt.slice(0, pos)
        var atIdx = before.lastIndexOf("@")
        if (atIdx < 0) {
            return null
        }
        if (atIdx > 0) {
            var chPrev = before.charAt(atIdx - 1)
            if (!/\s/.test(chPrev)) return null
        }
        var frag = before.slice(atIdx + 1)
        if (/[\s\n]/.test(frag)) {
            return null
        }
        return { start: atIdx, end: pos, query: frag }
    }

    function insertMentionToken(token) {
        var tok = String(token || "").trim()
        if (tok.length === 0) return
        mentionPopup.close()
        Workbench.clearContextSuggestions()
        var txt = inputArea.text || ""
        var hit = detectAtMentionToken()
        if (hit) {
            var before = txt.slice(0, hit.start)
            var after = txt.slice(hit.end)
            var insertStr = tok + (after.length > 0 && after.charAt(0) === " " ? "" : " ")
            inputArea.text = before + insertStr + after
            inputArea.cursorPosition = (before + insertStr).length
        } else {
            var prefix = (txt.length > 0 && !/\s$/.test(txt)) ? (txt + " ") : txt
            inputArea.text = prefix + tok + " "
            inputArea.cursorPosition = inputArea.text.length
        }
        inputArea.forceActiveFocus()
    }

    function openAtTrigger() {
        skillPicker.close()
        var txt = inputArea.text || ""
        var pos = inputArea.cursorPosition
        if (pos < 0 || pos > txt.length) pos = txt.length
        var hit = detectAtMentionToken()
        if (!hit) {
            var before = txt.slice(0, pos)
            var after = txt.slice(pos)
            var needSpace = before.length > 0 && !/\s$/.test(before)
            var ins = (needSpace ? " @" : "@")
            inputArea.text = before + ins + after
            inputArea.cursorPosition = (before + ins).length
        }
        root._mentionQuery = ""
        Workbench.requestContextSuggestions("")
        mentionPopup.open()
        inputArea.forceActiveFocus()
    }

    function sendCurrent() {
        var trimmed = inputArea.text.trim()
        var atts = root.pendingAttachments ? root.pendingAttachments.slice() : []
        if ((trimmed.length === 0 && atts.length === 0) || Workbench.turnRunning) return
        skillPicker.close()
        mentionPopup.close()
        Workbench.clearContextSuggestions()
        root.sendRequested(trimmed, atts)
        inputArea.text = ""
        root.pendingAttachments = []
    }

    function cycleInterlockMode() {
        var modes = ["read_only", "interactive", "auto_safe"]
        var idx = modes.indexOf(Workbench.interlockMode || "interactive")
        var next = modes[(idx + 1) % modes.length]
        Workbench.setInterlockMode(next)
    }

    readonly property color interlockHue: {
        var m = Workbench.interlockMode || "interactive"
        if (m === "read_only") return Theme.hueEmerald
        if (m === "auto_safe") return Theme.hueRose
        return Theme.hueAmber
    }

    readonly property string interlockIcon: {
        var m = Workbench.interlockMode || "interactive"
        if (m === "read_only") return Icons.lock
        if (m === "auto_safe") return Icons.shieldCheck
        return Icons.shieldAlert
    }

    readonly property string interlockLabel: {
        var m = Workbench.interlockMode || "interactive"
        if (m === "read_only") return qsTr("Read-only")
        if (m === "auto_safe") return qsTr("Auto-safe")
        return qsTr("Interactive")
    }

    function cycleReasoningEffort() {
        var levels = ["auto", "low", "medium", "high", "off"]
        var cur = Workbench.reasoningEffort || "auto"
        var idx = levels.indexOf(cur)
        var next = levels[(idx + 1) % levels.length]
        Workbench.setReasoningEffort(next)
    }

    readonly property color reasoningEffortHue: {
        var e = Workbench.reasoningEffort || "auto"
        if (e === "low") return Theme.hueCyan
        if (e === "medium") return Theme.accent
        if (e === "high") return Theme.hueAmber
        return Theme.textMuted
    }

    readonly property string reasoningEffortLabel: {
        var e = Workbench.reasoningEffort || "auto"
        if (e === "off") return qsTr("Off")
        if (e === "low") return qsTr("Low")
        if (e === "medium") return qsTr("Med")
        if (e === "high") return qsTr("High")
        return qsTr("Auto")
    }

    readonly property bool canSend: !Workbench.turnRunning &&
        (inputArea.text.trim().length > 0 || (root.pendingAttachments && root.pendingAttachments.length > 0))
    readonly property bool canCompact: Workbench.messagesModel && Workbench.messagesModel.count >= 6 && !Workbench.turnRunning

    implicitHeight: cardCol.implicitHeight + Theme.s3 * 2 + 2

    Timer {
        id: mentionDebounce
        interval: 120
        repeat: false
        onTriggered: {
            Workbench.requestContextSuggestions(root._mentionQuery)
            if (!mentionPopup.opened) {
                mentionPopup.open()
            }
        }
    }

    FileDialog {
        id: imageFileDlg
        title: qsTr("Attach Image or Schematic")
        fileMode: FileDialog.OpenFiles
        nameFilters: [qsTr("Images (*.png *.jpg *.jpeg *.webp *.bmp *.gif)")]
        onAccepted: {
            var files = imageFileDlg.selectedFiles || []
            for (var i = 0; i < files.length; ++i) {
                var img = Utils.readImageFile(files[i])
                if (img && img.ok) {
                    root.addAttachmentObj(img)
                }
            }
            inputArea.forceActiveFocus()
        }
    }

    SkillPicker {
        id: skillPicker
        x: outerCard.x
        y: outerCard.y - height - Theme.s2
        width: Math.min(520, outerCard.width)
        filterText: inputArea.text.indexOf("/") === 0 ? inputArea.text : ""
        onSkillSelected: function(cmd) {
            root.insertSkill(cmd)
        }
    }

    ContextMentionPopup {
        id: mentionPopup
        x: outerCard.x
        y: outerCard.y - height - Theme.s2
        width: Math.min(560, outerCard.width)
        onMentionSelected: function(tok) {
            root.insertMentionToken(tok)
        }
    }

    // Outer card: 1px crisp structural hairline normally, Rhine International Orange focus ring
    Rectangle {
        id: outerCard
        anchors.fill: parent
        radius: Theme.composerRadius
        color: imgDropArea.containsDrag
            ? Theme.accent
            : (inputArea.activeFocus ? Theme.accent : (cardHover.hovered ? Theme.borderStrong : Theme.border))

        Behavior on color {
            ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
        }

        HoverHandler {
            id: cardHover
        }

        DropArea {
            id: imgDropArea
            anchors.fill: parent
            onEntered: function(drag) {
                drag.accepted = drag.hasUrls
            }
            onDropped: function(drop) {
                if (!drop.hasUrls) return
                var urls = drop.urls || []
                for (var i = 0; i < urls.length; ++i) {
                    var img = Utils.readImageFile(urls[i])
                    if (img && img.ok) {
                        root.addAttachmentObj(img)
                    }
                }
            }
        }

        Rectangle {
            id: innerCard
            anchors.fill: parent
            anchors.margins: 1
            radius: Theme.composerRadius - 1
            color: Theme.bgSurface

            ColumnLayout {
                id: cardCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Theme.s3
                spacing: Theme.s2

                // Pending multimodal image attachments strip (hidden unless images attached)
                Flow {
                    id: attachmentsFlow
                    visible: root.pendingAttachments && root.pendingAttachments.length > 0
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    Repeater {
                        model: root.pendingAttachments
                        delegate: Rectangle {
                            id: attChip
                            required property int index
                            required property var modelData

                            height: 44
                            width: chipRow.implicitWidth + Theme.s2 * 2
                            radius: Theme.radiusMd
                            color: Theme.bgElevated
                            border.color: Theme.border
                            border.width: 1

                            RowLayout {
                                id: chipRow
                                anchors.centerIn: parent
                                spacing: Theme.s2

                                Rectangle {
                                    width: 32
                                    height: 32
                                    radius: Theme.radiusSm
                                    clip: true
                                    color: Theme.bgCanvas
                                    border.color: Theme.borderSubtle
                                    border.width: 1

                                    Image {
                                        anchors.fill: parent
                                        source: String(attChip.modelData.preview_url || "")
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                    }
                                }

                                ColumnLayout {
                                    spacing: 1
                                    Text {
                                        Layout.maximumWidth: 130
                                        text: String(attChip.modelData.name || "image.png")
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: Theme.weightMedium
                                        color: Theme.textPrimary
                                        elide: Text.ElideMiddle
                                    }
                                    Text {
                                        text: Utils.formatBytes(attChip.modelData.size_bytes || 0)
                                        font.family: Theme.fontMono
                                        font.pixelSize: 10
                                        color: Theme.textMuted
                                    }
                                }

                                IconButton {
                                    buttonSize: 20
                                    iconSize: 11
                                    iconName: Icons.close
                                    iconColor: Theme.textMuted
                                    tooltipText: qsTr("Remove attachment")
                                    onClicked: root.removeAttachmentAt(attChip.index)
                                }
                            }
                        }
                    }
                }

                ScrollView {
                    id: inputScroll
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(160, Math.max(40, inputArea.contentHeight))
                    clip: true
                    ScrollBar.vertical: AppScrollBar {}
                    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                    TextArea {
                        id: inputArea
                        width: inputScroll.availableWidth
                        placeholderText: root.needsAiSetup
                            ? qsTr("Connect an API or sign in to chat with Agent (/status and /help work offline)…")
                            : qsTr("Ask a question, type / for skills, @ for context, or paste an image (Ctrl+V)…")
                        placeholderTextColor: Theme.textMuted
                        color: Theme.textPrimary
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.chatTextSize
                        selectionColor: Theme.accentSubtle
                        selectedTextColor: Theme.textPrimary
                        wrapMode: TextArea.Wrap
                        selectByMouse: true
                        padding: Theme.s1
                        background: Item {}

                        onTextChanged: {
                            var t = inputArea.text
                            if (t.indexOf("/") === 0 && t.indexOf(" ") === -1 && t.indexOf("\n") === -1 && inputArea.activeFocus) {
                                mentionPopup.close()
                                if (!skillPicker.opened) {
                                    skillPicker.open()
                                }
                                return
                            } else if (skillPicker.opened && t.indexOf("/") !== 0) {
                                skillPicker.close()
                            }

                            var hit = root.detectAtMentionToken()
                            if (hit && inputArea.activeFocus) {
                                root._mentionQuery = hit.query
                                root._mentionStartPos = hit.start
                                mentionDebounce.restart()
                            } else if (mentionPopup.opened) {
                                mentionDebounce.stop()
                                mentionPopup.close()
                            }
                        }

                        Keys.onPressed: function(event) {
                            if (event.matches(StandardKey.Paste)) {
                                var clipImg = Utils.readClipboardImage()
                                if (clipImg && clipImg.ok) {
                                    root.addAttachmentObj(clipImg)
                                    event.accepted = true
                                    return
                                }
                            }

                            if (mentionPopup.opened) {
                                if (event.key === Qt.Key_Up) {
                                    event.accepted = true
                                    mentionPopup.moveUp()
                                    return
                                }
                                if (event.key === Qt.Key_Down) {
                                    event.accepted = true
                                    mentionPopup.moveDown()
                                    return
                                }
                                if (event.key === Qt.Key_Escape) {
                                    event.accepted = true
                                    mentionPopup.close()
                                    return
                                }
                                if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Tab)
                                        && !(event.modifiers & Qt.ShiftModifier)) {
                                    if (mentionPopup.acceptCurrent()) {
                                        event.accepted = true
                                        return
                                    }
                                }
                            }

                            if (skillPicker.opened) {
                                if (event.key === Qt.Key_Up) {
                                    event.accepted = true
                                    skillPicker.moveUp()
                                    return
                                }
                                if (event.key === Qt.Key_Down) {
                                    event.accepted = true
                                    skillPicker.moveDown()
                                    return
                                }
                                if (event.key === Qt.Key_Escape) {
                                    event.accepted = true
                                    skillPicker.close()
                                    return
                                }
                                if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Tab)
                                        && !(event.modifiers & Qt.ShiftModifier)) {
                                    if (skillPicker.acceptCurrent()) {
                                        event.accepted = true
                                        return
                                    }
                                }
                            }
                            if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                                    && !(event.modifiers & Qt.ShiftModifier)) {
                                event.accepted = true
                                root.sendCurrent()
                            }
                        }
                    }
                }

                // Quiet borderless bottom toolbar
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    // Skills trigger
                    Rectangle {
                        id: skillsTrigger
                        implicitWidth: skillsRow.implicitWidth + Theme.s2 * 2
                        implicitHeight: 26
                        radius: Theme.radiusSm
                        color: skillPicker.opened || skillsHover.hovered ? Theme.bgHover : "transparent"

                        HoverHandler { id: skillsHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler {
                            onTapped: skillPicker.opened ? skillPicker.close() : skillPicker.open()
                        }

                        RowLayout {
                            id: skillsRow
                            anchors.centerIn: parent
                            spacing: 4
                            Text {
                                text: "/"
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightSemiBold
                                color: skillPicker.opened ? Theme.accent : Theme.textMuted
                            }
                            Text {
                                text: qsTr("Skills")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                font.weight: Theme.weightMedium
                                color: skillPicker.opened || skillsHover.hovered ? Theme.textPrimary : Theme.textSecondary
                            }
                        }

                        AppToolTip {
                            visible: skillsHover.hovered
                            text: qsTr("Skills & slash commands")
                        }
                    }

                    // @ Context mention trigger
                    IconButton {
                        buttonSize: 26
                        iconSize: 14
                        iconName: Icons.atSign
                        active: mentionPopup.opened
                        iconColor: mentionPopup.opened ? Theme.accent : Theme.textMuted
                        tooltipText: qsTr("Mention file, symbol, RTOS, RTT, or Fault (@)")
                        onClicked: {
                            if (mentionPopup.opened) {
                                mentionPopup.close()
                            } else {
                                root.openAtTrigger()
                            }
                        }
                    }

                    // Attach image / schematic button
                    IconButton {
                        buttonSize: 26
                        iconSize: 14
                        iconName: Icons.paperclip
                        active: root.pendingAttachments && root.pendingAttachments.length > 0
                        iconColor: (root.pendingAttachments && root.pendingAttachments.length > 0) ? Theme.accent : Theme.textMuted
                        tooltipText: qsTr("Attach image or schematic (or Ctrl+V paste)")
                        onClicked: imageFileDlg.open()
                    }

                    // Compact context button (appears subtly when conversation grows >= 6 items)
                    IconButton {
                        visible: root.canCompact
                        buttonSize: 26
                        iconSize: 14
                        iconName: Icons.minimize2
                        iconColor: Theme.textMuted
                        tooltipText: qsTr("Compact conversation context (/compact)")
                        onClicked: Workbench.compactConversation()
                    }

                    // Model / Connect AI borderless link
                    Rectangle {
                        implicitWidth: Math.min(260, modelRow.implicitWidth + Theme.s2 * 2)
                        implicitHeight: 26
                        radius: Theme.radiusSm
                        color: modelHover.hovered ? Theme.bgHover : "transparent"

                        HoverHandler { id: modelHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler {
                            onTapped: root.needsAiSetup ? root.openAiConnectRequested("api") : root.openSettingsRequested("model")
                        }

                        RowLayout {
                            id: modelRow
                            anchors.centerIn: parent
                            spacing: 5

                            StatusDot {
                                visible: root.needsAiSetup
                                size: 6
                                color: Theme.hueAmber
                            }
                            Icon {
                                visible: !root.needsAiSetup
                                name: Icons.cpu
                                size: 12
                                color: Theme.textMuted
                            }
                            Text {
                                Layout.maximumWidth: 200
                                text: root.needsAiSetup
                                    ? qsTr("Connect AI")
                                    : ((Workbench.provider || "mock") + " · " + (Workbench.model || "mock-model"))
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                font.weight: root.needsAiSetup ? Theme.weightSemiBold : Theme.weightMedium
                                color: root.needsAiSetup ? Theme.hueAmber : (modelHover.hovered ? Theme.textPrimary : Theme.textSecondary)
                                elide: Text.ElideRight
                            }
                        }

                        AppToolTip {
                            visible: modelHover.hovered
                            text: root.needsAiSetup
                                ? qsTr("Connect API key or sign in to enable AI chat")
                                : qsTr("Configure LLM provider & model")
                        }
                    }

                    // Thinking visibility toggle
                    IconButton {
                        buttonSize: 26
                        iconSize: 14
                        iconName: Icons.brain
                        active: Settings.showThinking
                        iconColor: Settings.showThinking ? Theme.accent : Theme.textMuted
                        tooltipText: Settings.showThinking ? qsTr("Hide thinking chain") : qsTr("Show thinking chain")
                        onClicked: Settings.setShowThinking(!Settings.showThinking)
                    }

                    // Reasoning effort selector
                    Rectangle {
                        implicitWidth: effortRow.implicitWidth + Theme.s2 * 2
                        implicitHeight: 26
                        radius: Theme.radiusSm
                        color: effortHover.hovered ? Theme.bgHover : "transparent"

                        HoverHandler { id: effortHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.cycleReasoningEffort() }

                        RowLayout {
                            id: effortRow
                            anchors.centerIn: parent
                            spacing: 5

                            StatusDot {
                                size: 6
                                color: root.reasoningEffortHue
                            }
                            Text {
                                text: root.reasoningEffortLabel
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                font.weight: Theme.weightMedium
                                color: effortHover.hovered ? Theme.textPrimary : Theme.textSecondary
                            }
                        }

                        AppToolTip {
                            visible: effortHover.hovered
                            text: qsTr("Thinking effort: %1 (click to cycle)").arg(root.reasoningEffortLabel)
                        }
                    }

                    // Safety interlock selector
                    Rectangle {
                        implicitWidth: interlockRow.implicitWidth + Theme.s2 * 2
                        implicitHeight: 26
                        radius: Theme.radiusSm
                        color: interlockHover.hovered ? Theme.bgHover : "transparent"

                        HoverHandler { id: interlockHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.cycleInterlockMode() }

                        RowLayout {
                            id: interlockRow
                            anchors.centerIn: parent
                            spacing: 5

                            StatusDot {
                                size: 6
                                color: root.interlockHue
                            }
                            Text {
                                text: root.interlockLabel
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                font.weight: Theme.weightMedium
                                color: interlockHover.hovered ? Theme.textPrimary : Theme.textSecondary
                            }
                        }

                        AppToolTip {
                            visible: interlockHover.hovered
                            text: qsTr("Click to cycle safety interlock mode")
                        }
                    }

                    Item { Layout.fillWidth: true }

                    // Solid circular 32px Send / Stop button
                    Item {
                        id: actionBtn
                        Layout.preferredWidth: 32
                        Layout.preferredHeight: 32

                        readonly property bool interactive: Workbench.turnRunning || root.canSend

                        HoverHandler {
                            id: sendHover
                            enabled: actionBtn.interactive
                            cursorShape: actionBtn.interactive ? Qt.PointingHandCursor : Qt.ArrowCursor
                        }

                        TapHandler {
                            enabled: actionBtn.interactive
                            onTapped: {
                                if (Workbench.turnRunning) {
                                    Workbench.abortTurn()
                                } else {
                                    root.sendCurrent()
                                }
                            }
                        }

                        Rectangle {
                            id: sendCircle
                            anchors.fill: parent
                            radius: 16
                            opacity: Workbench.turnRunning ? 0.0 : 1.0
                            color: !root.canSend
                                ? Theme.bgElevated
                                : (sendHover.hovered ? Theme.accentHover : Theme.accent)
                            border.color: root.canSend ? "transparent" : Theme.border
                            border.width: 1

                            Behavior on opacity {
                                NumberAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
                            }
                            Behavior on color {
                                ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
                            }

                            Icon {
                                anchors.centerIn: parent
                                name: Icons.arrowUp
                                size: 16
                                color: root.canSend ? Theme.textOnAccent : Theme.textMuted
                            }
                        }

                        Rectangle {
                            id: stopCircle
                            anchors.fill: parent
                            radius: 16
                            opacity: Workbench.turnRunning ? 1.0 : 0.0
                            color: sendHover.hovered ? Qt.lighter(Theme.hueRose, 1.08) : Theme.hueRose

                            Behavior on opacity {
                                NumberAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
                            }

                            Icon {
                                anchors.centerIn: parent
                                name: Icons.square
                                size: 12
                                color: Theme.textOnAccent
                            }
                        }

                        AppToolTip {
                            visible: sendHover.hovered
                            text: Workbench.turnRunning ? qsTr("Stop generation") : qsTr("Send message")
                            shortcut: Workbench.turnRunning ? "Esc" : "Enter"
                        }
                    }
                }
            }
        }
    }
}
