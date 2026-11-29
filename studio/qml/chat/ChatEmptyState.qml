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

    readonly property var targetObj: Workbench.target || ({})
    readonly property var probeObj: Workbench.probe || ({})
    readonly property bool needsAiSetup: Workbench.engineStatus === "ready" && !Workbench.llmConfigured

    readonly property var accessCards: [
        {
            action: "api",
            badge: qsTr("API / Relay"),
            icon: Icons.plugZap,
            hue: Theme.hueCyan,
            title: qsTr("Connect API or Custom Gateway"),
            desc: qsTr("OpenAI, DeepSeek, Anthropic, Gemini, Ollama, OneAPI/NewAPI, or self-hosted endpoints")
        },
        {
            action: "account",
            badge: qsTr("Account"),
            icon: Icons.user,
            hue: Theme.accent,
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

    // Rhine Lab coordinate grid + orbital arcs backdrop
    AuroraBackdrop {
        anchors.fill: parent
        animated: Theme.animationsEnabled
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
            y: Math.max(Theme.s6, (emptyFlick.height - implicitHeight) / 2 - Theme.s2)
            width: Math.min(emptyFlick.width - Theme.s6 * 2, Theme.chatMaxWidth)
            height: implicitHeight
            spacing: Theme.s5

            // Hero Header: Rhine Lab Vector Insignia + Codex Calm Typography
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignHCenter
                spacing: Theme.s2 + 2

                RhineLogoMark {
                    Layout.alignment: Qt.AlignHCenter
                    size: 56
                    animated: Theme.animationsEnabled
                }

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    implicitWidth: serialHeroRow.implicitWidth + Theme.s3
                    implicitHeight: 20
                    radius: Theme.radiusPill
                    color: Theme.bgSurface
                    border.color: Theme.border
                    border.width: 1

                    RowLayout {
                        id: serialHeroRow
                        anchors.centerIn: parent
                        spacing: 6

                        StatusDot {
                            size: 5
                            color: Theme.accent
                        }
                        Text {
                            text: "RHINE LAB // CORTEX-M TELEMETRY HARNESS"
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            font.weight: Theme.weightBold
                            font.letterSpacing: 1.0
                            color: Theme.textSecondary
                        }
                    }
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    text: root.needsAiSetup ? qsTr("Connect AI to Unlock Full Harness") : qsTr("What are we debugging today?")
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
                    Layout.maximumWidth: 600
                    text: root.needsAiSetup
                        ? qsTr("Hardware probe, Live Watch, RTOS inspector, and RTT/UART logs are ready. Connect an API key or sign in with your account to use AI chat and skills.")
                        : qsTr("Closed-loop Cortex-M debugging with CMSIS-SVD register decode, non-blocking RTT/UART logs, and hardware safety interlocks.")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textMd
                    color: Theme.textSecondary
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
            }

            // Live Graphical Hardware & System Telemetry Overview Strip
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: telemetryGrid.implicitHeight + Theme.s3 * 2
                radius: Theme.radiusXl
                color: Theme.bgSurface
                border.color: Theme.border
                border.width: 1

                GridLayout {
                    id: telemetryGrid
                    anchors.fill: parent
                    anchors.margins: Theme.s3
                    columns: contentCol.width < 580 ? 2 : 4
                    columnSpacing: Theme.s3
                    rowSpacing: Theme.s2

                    // Tile 1: Target MCU
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: t1Col.implicitHeight + Theme.s2 * 2
                        radius: Theme.radiusLg
                        color: t1Hover.hovered ? Theme.bgHover : Theme.bgElevated
                        border.color: Theme.borderSubtle
                        border.width: 1

                        HoverHandler { id: t1Hover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.openPluginRequested("probe") }

                        ColumnLayout {
                            id: t1Col
                            anchors.fill: parent
                            anchors.margins: Theme.s2 + 2
                            spacing: 3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 5
                                Icon { name: Icons.cpu; size: 12; color: Theme.accent }
                                Text {
                                    text: qsTr("TARGET MCU")
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    font.weight: Theme.weightBold
                                    color: Theme.textMuted
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.targetObj.device || qsTr("Unassigned")
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                elide: Text.ElideRight
                            }
                        }
                    }

                    // Tile 2: SWD Probe Link
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: t2Col.implicitHeight + Theme.s2 * 2
                        radius: Theme.radiusLg
                        color: t2Hover.hovered ? Theme.bgHover : Theme.bgElevated
                        border.color: root.probeObj.connected
                            ? Theme.alpha(root.probeObj.halted ? Theme.hueAmber : Theme.hueEmerald, 0.45)
                            : Theme.borderSubtle
                        border.width: 1

                        HoverHandler { id: t2Hover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.openPluginRequested("probe") }

                        ColumnLayout {
                            id: t2Col
                            anchors.fill: parent
                            anchors.margins: Theme.s2 + 2
                            spacing: 3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 5
                                StatusDot {
                                    size: 6
                                    color: root.probeObj.connected ? (root.probeObj.halted ? Theme.hueAmber : Theme.hueEmerald) : Theme.textMuted
                                    pulsing: !!root.probeObj.connected && root.probeObj.halted === false
                                }
                                Text {
                                    text: qsTr("SWD LINK")
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    font.weight: Theme.weightBold
                                    color: Theme.textMuted
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.probeObj.connected
                                    ? ((root.probeObj.backend || "SWD").toUpperCase() + " · " + (root.probeObj.halted ? qsTr("Halted") : qsTr("Online")))
                                    : qsTr("Disconnected")
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightSemiBold
                                color: root.probeObj.connected ? (root.probeObj.halted ? Theme.hueAmber : Theme.hueEmerald) : Theme.textSecondary
                                elide: Text.ElideRight
                            }
                        }
                    }

                    // Tile 3: Symbols / DWARF
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: t3Col.implicitHeight + Theme.s2 * 2
                        radius: Theme.radiusLg
                        color: t3Hover.hovered ? Theme.bgHover : Theme.bgElevated
                        border.color: Theme.borderSubtle
                        border.width: 1

                        HoverHandler { id: t3Hover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.openPluginRequested("watch") }

                        ColumnLayout {
                            id: t3Col
                            anchors.fill: parent
                            anchors.margins: Theme.s2 + 2
                            spacing: 3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 5
                                Icon { name: Icons.fileCode; size: 12; color: Theme.hueCyan }
                                Text {
                                    text: qsTr("TELEMETRY")
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    font.weight: Theme.weightBold
                                    color: Theme.textMuted
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: (root.targetObj.elfExists ? "ELF OK" : "No ELF") + " · " + (root.targetObj.svdExists ? "SVD OK" : "No SVD")
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightSemiBold
                                color: root.targetObj.elfExists ? Theme.hueCyan : Theme.textSecondary
                                elide: Text.ElideRight
                            }
                        }
                    }

                    // Tile 4: AI Model Engine
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: t4Col.implicitHeight + Theme.s2 * 2
                        radius: Theme.radiusLg
                        color: t4Hover.hovered ? Theme.bgHover : Theme.bgElevated
                        border.color: root.needsAiSetup ? Theme.alpha(Theme.hueAmber, 0.45) : Theme.borderSubtle
                        border.width: 1

                        HoverHandler { id: t4Hover; cursorShape: Qt.PointingHandCursor }
                        TapHandler {
                            onTapped: root.needsAiSetup ? root.connectApiRequested() : root.openModelSettingsRequested()
                        }

                        ColumnLayout {
                            id: t4Col
                            anchors.fill: parent
                            anchors.margins: Theme.s2 + 2
                            spacing: 3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 5
                                Icon { name: Icons.sparkles; size: 12; color: root.needsAiSetup ? Theme.hueAmber : Theme.hueIndigo }
                                Text {
                                    text: qsTr("AI MODEL")
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    font.weight: Theme.weightBold
                                    color: Theme.textMuted
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.needsAiSetup
                                    ? qsTr("Setup Needed")
                                    : (Workbench.model || Settings.model || "default")
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightSemiBold
                                color: root.needsAiSetup ? Theme.hueAmber : Theme.textPrimary
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }

            // Standby Guidance Cards when AI Model is not yet connected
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
                            radius: Theme.radiusXl
                            color: accHover.hovered ? Theme.bgElevated : Theme.bgSurface
                            border.color: accHover.hovered ? Theme.alpha(accCard.modelData.hue, 0.72) : Theme.borderSubtle
                            border.width: 1
                            activeFocusOnTab: true

                            transform: Translate {
                                y: accHover.hovered ? -2 : 0
                                Behavior on y {
                                    NumberAnimation {
                                        duration: Theme.animationsEnabled ? Theme.animFast : 0
                                        easing.type: Theme.easingType
                                    }
                                }
                            }

                            Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                            Behavior on border.color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                            Keys.onReturnPressed: accCard.modelData.action === "account" ? root.signInRequested() : root.connectApiRequested()
                            Keys.onSpacePressed: accCard.modelData.action === "account" ? root.signInRequested() : root.connectApiRequested()

                            HoverHandler { id: accHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler {
                                onTapped: accCard.modelData.action === "account" ? root.signInRequested() : root.connectApiRequested()
                            }

                            RowLayout {
                                id: accRow
                                anchors.fill: parent
                                anchors.margins: Theme.s4
                                spacing: Theme.s3

                                IconChip {
                                    Layout.alignment: Qt.AlignTop
                                    size: 38
                                    icon: accCard.modelData.icon
                                    hue: accCard.modelData.hue
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s1

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            Layout.fillWidth: true
                                            text: accCard.modelData.title
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textBase
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }

                                        Rectangle {
                                            implicitWidth: accBadgeText.implicitWidth + Theme.s2 + 2
                                            implicitHeight: 20
                                            radius: Theme.radiusSm + 2
                                            color: Theme.alpha(accCard.modelData.hue, Theme.isDark ? 0.14 : 0.10)
                                            border.color: Theme.alpha(accCard.modelData.hue, 0.30)
                                            border.width: 1

                                            Text {
                                                id: accBadgeText
                                                anchors.centerIn: parent
                                                text: accCard.modelData.badge
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textXs
                                                font.weight: Theme.weightSemiBold
                                                color: accCard.modelData.hue
                                            }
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

                Flow {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: Theme.s3

                    Pill {
                        dot: true
                        hue: Theme.hueEmerald
                        icon: Icons.shieldCheck
                        text: qsTr("Hardware Debug Ready Offline")
                    }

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
                        text: qsTr("Full Model Settings")
                        onClicked: root.openModelSettingsRequested()
                    }
                }
            }

            // Quick Diagnostic Playbook Cards
            GridLayout {
                visible: !root.needsAiSetup
                Layout.fillWidth: true
                columns: contentCol.width < 560 ? 1 : 2
                columnSpacing: Theme.s3
                rowSpacing: Theme.s3

                Repeater {
                    model: root.skillCards

                    delegate: Rectangle {
                        id: card
                        required property var modelData
                        readonly property var meta: PluginRegistry.skillMeta(modelData.cmd)
                        readonly property color hue: meta ? meta.hue : Theme.hueIndigo
                        readonly property string iconName: meta ? meta.icon : Icons.sparkles

                        Layout.fillWidth: true
                        implicitHeight: cardRow.implicitHeight + Theme.s4 * 2
                        radius: Theme.radiusXl
                        color: cardHover.hovered ? Theme.bgElevated : Theme.bgSurface
                        border.color: cardHover.hovered ? Theme.alpha(card.hue, 0.72) : Theme.borderSubtle
                        border.width: 1
                        activeFocusOnTab: true

                        transform: Translate {
                            y: cardHover.hovered ? -2 : 0
                            Behavior on y {
                                NumberAnimation {
                                    duration: Theme.animationsEnabled ? Theme.animFast : 0
                                    easing.type: Theme.easingType
                                }
                            }
                        }

                        Behavior on color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }
                        Behavior on border.color { ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 } }

                        Keys.onReturnPressed: root.skillClicked(card.modelData.cmd)
                        Keys.onSpacePressed: root.skillClicked(card.modelData.cmd)

                        HoverHandler { id: cardHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler { onTapped: root.skillClicked(card.modelData.cmd) }

                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: -3
                            radius: Theme.radiusXl + 2
                            color: "transparent"
                            border.color: Theme.accent
                            border.width: Theme.focusRingWidth
                            visible: card.activeFocus
                        }

                        RowLayout {
                            id: cardRow
                            anchors.fill: parent
                            anchors.margins: Theme.s4
                            spacing: Theme.s3

                            IconChip {
                                Layout.alignment: Qt.AlignTop
                                size: 38
                                icon: card.iconName
                                hue: card.hue
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s1

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.s2

                                    Text {
                                        Layout.fillWidth: true
                                        text: card.modelData.title
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textBase
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        implicitWidth: cmdText.implicitWidth + Theme.s2 + 2
                                        implicitHeight: 20
                                        radius: Theme.radiusSm + 2
                                        color: Theme.alpha(card.hue, Theme.isDark ? 0.14 : 0.10)
                                        border.color: Theme.alpha(card.hue, 0.30)
                                        border.width: 1

                                        Text {
                                            id: cmdText
                                            anchors.centerIn: parent
                                            text: card.modelData.cmd
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: card.hue
                                        }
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
