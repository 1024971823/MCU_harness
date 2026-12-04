pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root

    signal sendRequested(string text)
    signal openSettingsRequested(string section)
    signal openAiConnectRequested(string tab)

    property alias text: inputArea.text
    readonly property bool needsAiSetup: Workbench.engineStatus === "ready" && !Workbench.llmConfigured

    function focusInput() {
        inputArea.forceActiveFocus()
    }

    function insertSkill(cmd) {
        var c = String(cmd || "").trim()
        if (c.length === 0) return
        skillPicker.close()
        inputArea.text = c + " "
        inputArea.cursorPosition = inputArea.text.length
        inputArea.forceActiveFocus()
    }

    function sendCurrent() {
        var trimmed = inputArea.text.trim()
        if (trimmed.length === 0 || Workbench.turnRunning) return
        skillPicker.close()
        root.sendRequested(trimmed)
        inputArea.text = ""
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

    readonly property bool canSend: !Workbench.turnRunning && inputArea.text.trim().length > 0

    implicitHeight: cardCol.implicitHeight + Theme.s3 * 2 + 2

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

    // Outer card: 1px crisp structural hairline normally, Rhine International Orange focus ring
    Rectangle {
        id: outerCard
        anchors.fill: parent
        radius: Theme.composerRadius
        color: inputArea.activeFocus ? Theme.accent : (cardHover.hovered ? Theme.borderStrong : Theme.border)

        Behavior on color {
            ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
        }

        HoverHandler {
            id: cardHover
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
                            : qsTr("Ask a question or type / for skills (Enter to send, Shift+Enter for newline)…")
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
                                if (!skillPicker.opened) {
                                    skillPicker.open()
                                }
                            } else if (skillPicker.opened && t.indexOf("/") !== 0) {
                                skillPicker.close()
                            }
                        }

                        Keys.onPressed: function(event) {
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
                    spacing: Theme.s3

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
                                Layout.maximumWidth: 220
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

                    // Thinking toggle
                    IconButton {
                        buttonSize: 26
                        iconSize: 14
                        iconName: Icons.brain
                        active: Settings.showThinking
                        iconColor: Settings.showThinking ? Theme.accent : Theme.textMuted
                        tooltipText: Settings.showThinking ? qsTr("Hide thinking chain") : qsTr("Show thinking chain")
                        onClicked: Settings.setShowThinking(!Settings.showThinking)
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
