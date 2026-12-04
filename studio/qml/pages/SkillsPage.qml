pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    signal runSkillRequested(string cmd)
    signal openAiConnectRequested(string tab)

    property string searchText: ""
    readonly property bool needsAiSetup: Workbench.engineStatus === "ready" && !Workbench.llmConfigured

    readonly property var quickCommands: [
        { cmd: "/status",   desc: qsTr("Print live probe, target, and telemetry status"), icon: Icons.cpu },
        { cmd: "/audit",    desc: qsTr("Summarize recent safety interlock decisions"),      icon: Icons.shieldCheck },
        { cmd: "/compact",  desc: qsTr("Summarize and compact conversation context"),     icon: Icons.layers },
        { cmd: "/clear",    desc: qsTr("Clear current conversation messages"),            icon: Icons.trash },
        { cmd: "/sessions", desc: qsTr("List saved engineering sessions"),                icon: Icons.history },
        { cmd: "/help",     desc: qsTr("Show available slash commands & tools"),          icon: Icons.info }
    ]

    ScrollView {
        id: scroll
        anchors.fill: parent
        clip: true
        ScrollBar.vertical: AppScrollBar {}
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Item {
            width: scroll.availableWidth
            implicitHeight: mainCol.implicitHeight + Theme.s8 * 2

            ColumnLayout {
                id: mainCol
                anchors.top: parent.top
                anchors.topMargin: Theme.s6
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width - Theme.s6 * 2, 1020)
                spacing: Theme.s5

                // Clean open page header
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s4

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Text {
                            text: qsTr("Diagnostic Skills")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textXl
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                        }
                        Text {
                            text: qsTr("Run firmware analysis playbooks and quick commands in the active workspace")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    SearchField {
                        Layout.preferredWidth: 280
                        placeholderText: qsTr("Filter skills...")
                        text: root.searchText
                        onTextEdited: root.searchText = text
                        onCleared: root.searchText = ""
                    }
                }

                // Compact Standby AI notice bar (shown only when LLM is not configured)
                Rectangle {
                    visible: root.needsAiSetup
                    Layout.fillWidth: true
                    implicitHeight: setupRow.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusMd
                    color: Theme.alpha(Theme.hueAmber, Theme.isDark ? 0.10 : 0.06)
                    border.color: Theme.alpha(Theme.hueAmber, 0.35)
                    border.width: 1

                    RowLayout {
                        id: setupRow
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        Icon { name: Icons.plugZap; size: 15; color: Theme.hueAmber }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Connect an API key or sign in with your account to execute AI playbooks.")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }
                        AppButton {
                            buttonSize: "sm"
                            variant: "primary"
                            text: qsTr("Connect AI")
                            onClicked: root.openAiConnectRequested("api")
                        }
                    }
                }

                // Playbooks Grid
                GridLayout {
                    Layout.fillWidth: true
                    columns: Math.max(1, Math.floor((width + Theme.s4) / (300 + Theme.s4)))
                    columnSpacing: Theme.s4
                    rowSpacing: Theme.s4

                    Repeater {
                        id: skillRep
                        model: Workbench.playbooksModel

                        delegate: Rectangle {
                            id: skillCard
                            required property string name
                            required property string command
                            required property string title
                            required property string description
                            required property string usage
                            required property var recommendedTools

                            readonly property var meta: PluginRegistry.skillMeta(command)
                            readonly property string iconName: meta.icon
                            readonly property bool matches: {
                                var q = root.searchText.trim().toLowerCase()
                                if (q.length === 0) return true
                                if (command.toLowerCase().indexOf(q) !== -1) return true
                                if (title.toLowerCase().indexOf(q) !== -1) return true
                                if (description.toLowerCase().indexOf(q) !== -1) return true
                                var tools = recommendedTools || []
                                for (var i = 0; i < tools.length; ++i) {
                                    if (String(tools[i]).toLowerCase().indexOf(q) !== -1) return true
                                }
                                return false
                            }

                            visible: matches
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            Layout.fillHeight: true
                            implicitHeight: cardCol.implicitHeight + Theme.s4 * 2
                            radius: Theme.radiusLg
                            color: cardHover.hovered ? Theme.bgElevated : Theme.bgSurface
                            border.color: cardHover.hovered ? Theme.borderStrong : Theme.border
                            border.width: 1

                            Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                            Behavior on border.color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                            HoverHandler { id: cardHover }

                            ColumnLayout {
                                id: cardCol
                                anchors.fill: parent
                                anchors.margins: Theme.s4
                                spacing: Theme.s3

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Icon {
                                        name: skillCard.iconName
                                        size: 16
                                        color: Theme.accent
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: skillCard.title
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textMd
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        text: skillCard.command
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: Theme.weightMedium
                                        color: Theme.textMuted
                                    }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: skillCard.description
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textSm
                                    color: Theme.textSecondary
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 3
                                    elide: Text.ElideRight
                                }

                                Item { Layout.fillHeight: true }

                                Divider { Layout.fillWidth: true }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Text {
                                        Layout.fillWidth: true
                                        text: skillCard.usage || skillCard.command
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textMuted
                                        elide: Text.ElideRight
                                    }

                                    AppButton {
                                        buttonSize: "sm"
                                        variant: "secondary"
                                        iconName: Icons.play
                                        text: root.needsAiSetup ? qsTr("Connect & Run") : qsTr("Run")
                                        onClicked: {
                                            if (root.needsAiSetup) {
                                                root.openAiConnectRequested("api")
                                            } else {
                                                root.runSkillRequested(skillCard.command)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Divider { Layout.fillWidth: true }

                // Quick Commands Section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s3

                    Text {
                        text: qsTr("Quick Commands")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textMd
                        font.weight: Theme.weightMedium
                        color: Theme.textPrimary
                    }

                    GridLayout {
                        Layout.fillWidth: true
                        columns: Math.max(1, Math.floor((width + Theme.s3) / (280 + Theme.s3)))
                        columnSpacing: Theme.s3
                        rowSpacing: Theme.s2

                        Repeater {
                            model: root.quickCommands

                            delegate: Rectangle {
                                id: qCard
                                required property var modelData
                                readonly property bool matches: {
                                    var q = root.searchText.trim().toLowerCase()
                                    if (q.length === 0) return true
                                    return modelData.cmd.toLowerCase().indexOf(q) !== -1
                                        || modelData.desc.toLowerCase().indexOf(q) !== -1
                                }

                                visible: matches
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                implicitHeight: qRow.implicitHeight + Theme.s2 * 2 + 2
                                radius: Theme.radiusMd
                                color: qHover.hovered ? Theme.bgElevated : Theme.bgSurface
                                border.color: qHover.hovered ? Theme.borderStrong : Theme.border
                                border.width: 1

                                HoverHandler { id: qHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler { onTapped: root.runSkillRequested(qCard.modelData.cmd) }

                                RowLayout {
                                    id: qRow
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2 + 2
                                    spacing: Theme.s2 + 2

                                    Icon {
                                        name: qCard.modelData.icon
                                        size: 14
                                        color: qHover.hovered ? Theme.accent : Theme.textSecondary
                                    }

                                    Text {
                                        text: qCard.modelData.cmd
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: qCard.modelData.desc
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        elide: Text.ElideRight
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
