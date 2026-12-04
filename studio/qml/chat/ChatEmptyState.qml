pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root

    signal skillClicked(string cmd)
    signal connectApiRequested()
    signal signInRequested()
    signal useMockRequested()
    signal openModelSettingsRequested()
    signal openPluginRequested(string pluginId)

    readonly property bool needsAiSetup: Workbench.engineStatus === "ready" && !Workbench.llmConfigured

    readonly property var accessCards: [
        {
            action: "api",
            badge: qsTr("API / Relay"),
            icon: Icons.plugZap,
            title: qsTr("Connect API or Custom Gateway"),
            desc: qsTr("OpenAI, DeepSeek, Anthropic, Gemini, Ollama, OneAPI/NewAPI, or self-hosted endpoints")
        },
        {
            action: "account",
            badge: qsTr("Account"),
            icon: Icons.user,
            title: qsTr("Sign In with Account"),
            desc: qsTr("Authenticate via your team or cloud account gateway without manual key setup")
        }
    ]

    readonly property var skillCards: [
        {
            cmd: "/crash",
            title: qsTr("Diagnose HardFault"),
            desc: qsTr("Decode CFSR/HFSR, stacked PC/LR & RTOS tasks")
        },
        {
            cmd: "/doctor",
            title: qsTr("Peripheral Doctor"),
            desc: qsTr("Verify RCC clocks, NVIC, GPIO AF & live SVD diff")
        },
        {
            cmd: "/bringup",
            title: qsTr("Board Bring-Up"),
            desc: qsTr("Inspect .ioc wiring, build ELF & check boot logs")
        },
        {
            cmd: "/refactor",
            title: qsTr("Architecture Refactor"),
            desc: qsTr("Audit HAL/BSP boundaries, ISR safety & footprint")
        }
    ]

    AuroraBackdrop {
        anchors.fill: parent
    }

    Flickable {
        id: emptyFlick
        anchors.fill: parent
        clip: true
        contentWidth: width
        contentHeight: Math.max(height, contentCol.implicitHeight + Theme.s8 * 2)
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: AppScrollBar {}

        ColumnLayout {
            id: contentCol
            x: Math.max(Theme.s6, (emptyFlick.width - width) / 2)
            y: Math.max(Theme.s6, (emptyFlick.height - implicitHeight) / 2 - Theme.s4)
            width: Math.min(emptyFlick.width - Theme.s6 * 2, 680)
            height: implicitHeight
            spacing: Theme.s6

            // Hero: 40px mark + 26px display title + 1 short line
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.s2 + 2

                RhineLogoMark {
                    Layout.alignment: Qt.AlignHCenter
                    size: 40
                    animated: false
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    text: root.needsAiSetup ? qsTr("Connect AI to Start Debugging") : qsTr("What are we debugging today?")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.text2xl
                    font.weight: Theme.weightSemiBold
                    color: Theme.textPrimary
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    Layout.maximumWidth: 520
                    text: root.needsAiSetup
                        ? qsTr("Probe, Live Watch, RTOS, and RTT are ready. Connect a model to enable AI chat.")
                        : qsTr("Closed-loop Cortex-M debugging with SVD register decode, RTT logs, and safety interlocks.")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textBase
                    color: Theme.textSecondary
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
            }

            // Standby AI Setup Panel (shown only when LLM is not configured)
            ColumnLayout {
                visible: root.needsAiSetup
                Layout.fillWidth: true
                spacing: Theme.s4

                GridLayout {
                    Layout.fillWidth: true
                    columns: contentCol.width < 560 ? 1 : 2
                    columnSpacing: Theme.s3
                    rowSpacing: Theme.s3

                    Repeater {
                        model: root.accessCards

                        delegate: Rectangle {
                            id: accCard
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: accRow.implicitHeight + Theme.s4 * 2
                            radius: Theme.radiusLg
                            color: accHover.hovered ? Theme.bgElevated : Theme.bgSurface
                            border.color: accHover.hovered ? Theme.borderStrong : Theme.border
                            border.width: 1
                            activeFocusOnTab: true

                            Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                            Behavior on border.color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                            HoverHandler { id: accHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler {
                                onTapped: {
                                    if (accCard.modelData.action === "api") {
                                        root.connectApiRequested()
                                    } else {
                                        root.signInRequested()
                                    }
                                }
                            }

                            RowLayout {
                                id: accRow
                                anchors.fill: parent
                                anchors.margins: Theme.s4
                                spacing: Theme.s3

                                Icon {
                                    Layout.alignment: Qt.AlignTop
                                    name: accCard.modelData.icon
                                    size: 16
                                    color: Theme.accent
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 4

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: accCard.modelData.title
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textMd
                                            font.weight: Theme.weightMedium
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            text: accCard.modelData.badge
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textMuted
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: accCard.modelData.desc
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textSm
                                        color: Theme.textSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }
                        }
                    }
                }

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: Theme.s3

                    AppButton {
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Icons.flask
                        text: qsTr("Try Offline Mock Mode")
                        onClicked: root.useMockRequested()
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: "ghost"
                        iconName: Icons.settings2
                        text: qsTr("Model Settings")
                        onClicked: root.openModelSettingsRequested()
                    }
                }
            }

            // Quiet 2x2 starter prompt cards
            GridLayout {
                visible: !root.needsAiSetup
                Layout.fillWidth: true
                columns: contentCol.width < 540 ? 1 : 2
                columnSpacing: Theme.s3
                rowSpacing: Theme.s3

                Repeater {
                    model: root.skillCards

                    delegate: Rectangle {
                        id: card
                        required property var modelData
                        readonly property var meta: PluginRegistry.skillMeta(modelData.cmd)
                        readonly property string iconName: meta ? meta.icon : Icons.sparkles

                        Layout.fillWidth: true
                        implicitHeight: cardRow.implicitHeight + Theme.s3 * 2 + 2
                        radius: Theme.radiusLg
                        color: cardHover.hovered ? Theme.bgElevated : Theme.bgSurface
                        border.color: cardHover.hovered ? Theme.borderStrong : Theme.border
                        border.width: 1
                        activeFocusOnTab: true

                        Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                        Behavior on border.color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                        Keys.onReturnPressed: root.skillClicked(card.modelData.cmd)
                        Keys.onSpacePressed: root.skillClicked(card.modelData.cmd)

                        HoverHandler { id: cardHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.skillClicked(card.modelData.cmd) }

                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: -3
                            radius: Theme.radiusLg + 2
                            color: "transparent"
                            border.color: Theme.accent
                            border.width: Theme.focusRingWidth
                            visible: card.activeFocus
                        }

                        RowLayout {
                            id: cardRow
                            anchors.fill: parent
                            anchors.margins: Theme.s3 + 2
                            spacing: Theme.s3

                            Icon {
                                Layout.alignment: Qt.AlignTop
                                name: card.iconName
                                size: 16
                                color: cardHover.hovered ? Theme.accent : Theme.textSecondary
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 3

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Text {
                                        Layout.fillWidth: true
                                        text: card.modelData.title
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textMd
                                        font.weight: Theme.weightMedium
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        text: card.modelData.cmd
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        color: cardHover.hovered ? Theme.accent : Theme.textMuted
                                    }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: card.modelData.desc
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textSm
                                    color: Theme.textSecondary
                                    elide: Text.ElideRight
                                    maximumLineCount: 1
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
