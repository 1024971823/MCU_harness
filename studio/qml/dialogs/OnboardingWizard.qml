pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Dialogs
import QtQuick.Layouts
import McuStudio
import "../components"

AppDialog {
    id: root
    signal completed()

    property int stepIndex: 0
    property string selectedDir: (Workbench.target && Workbench.target.projectDir) ? Workbench.target.projectDir : ""
    property string draftProvider: Settings.provider || "deepseek"
    property string draftModel: Settings.model || "deepseek-chat"
    property string draftBaseUrl: Settings.baseUrl || ""
    property string draftApiFormat: Settings.apiFormat || "openai"
    property string draftApiKey: Settings.apiKey || ""
    property string draftMode: Workbench.interlockMode || "interactive"
    property bool customUrlMissing: false

    dialogWidth: 720
    iconName: Icons.sparkles
    iconColor: Theme.hueViolet
    title: qsTr("Welcome to MCU Harness Studio")
    subtitle: qsTr("Configure your workspace, AI model provider, and hardware safety interlocks")

    FolderDialog {
        id: wizFolderDlg
        title: qsTr("Select Embedded Firmware Project")
        onAccepted: root.selectedDir = selectedFolder
    }

    // 4-Step Progress Stepper
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.s2

        Repeater {
            model: [
                { num: "1", label: qsTr("Welcome") },
                { num: "2", label: qsTr("Project") },
                { num: "3", label: qsTr("AI Model") },
                { num: "4", label: qsTr("Safety & License") }
            ]

            delegate: Rectangle {
                id: stepPill
                required property var modelData
                required property int index
                readonly property bool current: root.stepIndex === index
                readonly property bool done: root.stepIndex > index

                Layout.fillWidth: true
                Layout.preferredWidth: 1
                implicitHeight: 36
                radius: Theme.radiusLg
                color: current ? Theme.accentSubtle : (done ? Theme.successSubtle : Theme.bgElevated)
                border.color: current ? Theme.accent : (done ? Theme.alpha(Theme.success, 0.5) : Theme.borderSubtle)
                border.width: 1

                HoverHandler { cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.stepIndex = stepPill.index }

                RowLayout {
                    anchors.centerIn: parent
                    spacing: Theme.s2

                    Rectangle {
                        Layout.preferredWidth: 20
                        Layout.preferredHeight: 20
                        radius: 10
                        color: stepPill.current ? Theme.accent : (stepPill.done ? Theme.success : Theme.borderStrong)

                        Text {
                            anchors.centerIn: parent
                            text: stepPill.done ? "✓" : stepPill.modelData.num
                            font.family: Theme.fontSans
                            font.pixelSize: 10
                            font.weight: Theme.weightBold
                            color: Theme.textOnAccent
                        }
                    }

                    Text {
                        text: stepPill.modelData.label
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textSm
                        font.weight: stepPill.current ? Theme.weightSemiBold : Theme.weightMedium
                        color: stepPill.current ? Theme.textPrimary : Theme.textSecondary
                    }
                }
            }
        }
    }

    Divider { Layout.fillWidth: true }

    // Step Content Container (accommodates optional Custom API URL & Protocol fields)
    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: 332

        // STEP 1: Welcome, Theme, Language
        ColumnLayout {
            visible: root.stepIndex === 0
            anchors.fill: parent
            spacing: Theme.s4

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: heroRow.implicitHeight + Theme.s3 * 2
                radius: Theme.radiusLg
                color: Theme.bgElevated
                border.color: Theme.borderSubtle
                border.width: 1

                RowLayout {
                    id: heroRow
                    anchors.fill: parent
                    anchors.margins: Theme.s3
                    spacing: Theme.s3

                    AgentOrb {
                        size: 38
                        animated: false
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Closed-loop embedded AI engineering with zero-compromise hardware safety.")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textMd
                        font.weight: Theme.weightMedium
                        color: Theme.textPrimary
                        wrapMode: Text.WordWrap
                    }
                }
            }

            SettingRow {
                title: qsTr("Appearance")
                description: qsTr("Choose Dark, Light, or System theme")

                SegmentedControl {
                    currentValue: Settings.theme || "system"
                    items: [
                        { value: "system", label: qsTr("System"), icon: Icons.monitor },
                        { value: "dark",   label: qsTr("Dark"),   icon: Icons.moon },
                        { value: "light",  label: qsTr("Light"),  icon: Icons.sun }
                    ]
                    onActivated: function(val) { Settings.setTheme(val) }
                }
            }

            SettingRow {
                title: qsTr("Language")
                description: qsTr("Interface localization")

                SegmentedControl {
                    currentValue: Settings.language || "en"
                    items: [
                        { value: "en",    label: "English" },
                        { value: "zh_CN", label: "简体中文" }
                    ]
                    onActivated: function(val) { Settings.setLanguage(val) }
                }
            }

            Item { Layout.fillHeight: true }
        }

        // STEP 2: Project Directory
        ColumnLayout {
            visible: root.stepIndex === 1
            anchors.fill: parent
            spacing: Theme.s4

            Text {
                Layout.fillWidth: true
                text: qsTr("Select your embedded firmware repository (CMake, Makefile, .ioc, .svd, and ELF build directory).")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textBase
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.s2

                AppTextField {
                    Layout.fillWidth: true
                    monospace: true
                    placeholderText: "/path/to/stm32h563-firmware"
                    text: root.selectedDir
                    onTextEdited: root.selectedDir = text
                }

                AppButton {
                    variant: "secondary"
                    iconName: Icons.folderOpen
                    text: qsTr("Browse...")
                    onClicked: wizFolderDlg.open()
                }
            }

            Card {
                Layout.fillWidth: true
                iconName: Icons.microchip
                title: qsTr("Auto-Discovery")
                Text {
                    Layout.fillWidth: true
                    text: qsTr("MCU Harness automatically discovers mcu-harness.toml, STM32CubeMX .ioc pinouts, CMSIS-SVD files, and build/*.elf symbols.")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                    wrapMode: Text.WordWrap
                }
            }

            Item { Layout.fillHeight: true }
        }

        // STEP 3: AI Model + Custom API + Offline Mock Skip
        ColumnLayout {
            visible: root.stepIndex === 2
            anchors.fill: parent
            spacing: Theme.s2 + 2

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.s3

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    spacing: Theme.s1
                    Text { text: qsTr("Provider"); font.family: Theme.fontSans; font.pixelSize: Theme.textSm; color: Theme.textSecondary }
                    AppComboBox {
                        Layout.fillWidth: true
                        model: ["deepseek", "openai", "qwen", "openrouter", "anthropic", "gemini", "ollama", "vllm", "custom", "mock"]
                        currentIndex: Math.max(0, ["deepseek", "openai", "qwen", "openrouter", "anthropic", "gemini", "ollama", "vllm", "custom", "mock"].indexOf(root.draftProvider))
                        onActivated: {
                            root.draftProvider = currentText
                            root.customUrlMissing = false
                            if (currentText === "custom" && root.draftModel === "deepseek-chat") {
                                root.draftModel = ""
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    spacing: Theme.s1
                    Text { text: qsTr("Model ID"); font.family: Theme.fontSans; font.pixelSize: Theme.textSm; color: Theme.textSecondary }
                    AppTextField {
                        Layout.fillWidth: true
                        monospace: true
                        placeholderText: root.draftProvider === "custom" ? "default" : "deepseek-chat"
                        text: root.draftModel
                        onTextEdited: root.draftModel = text
                    }
                }
            }

            RowLayout {
                visible: root.draftProvider === "custom"
                Layout.fillWidth: true
                spacing: Theme.s3

                Text {
                    text: qsTr("Protocol")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                }

                SegmentedControl {
                    Layout.fillWidth: true
                    compact: true
                    currentValue: root.draftApiFormat
                    items: [
                        { value: "openai",           label: qsTr("OpenAI") },
                        { value: "openai_responses", label: qsTr("Responses") },
                        { value: "anthropic",        label: qsTr("Anthropic") },
                        { value: "gemini",           label: qsTr("Gemini") }
                    ]
                    onActivated: function(val) { root.draftApiFormat = val }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.s1
                Text {
                    text: root.draftProvider === "custom" ? qsTr("API Base URL (Required)") : qsTr("Base URL (Optional)")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                }
                AppTextField {
                    Layout.fillWidth: true
                    monospace: true
                    placeholderText: root.draftProvider === "custom" && root.draftApiFormat === "anthropic"
                        ? "https://claude-proxy.example.com"
                        : (root.draftProvider === "custom" && root.draftApiFormat === "gemini"
                            ? "https://gemini-proxy.example.com"
                            : "https://api.example.com/v1")
                    text: root.draftBaseUrl
                    errorText: root.customUrlMissing ? qsTr("Please enter an http(s):// Base URL for Custom API") : ""
                    onTextEdited: {
                        root.draftBaseUrl = text
                        if (text.trim().length > 0) root.customUrlMissing = false
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.s1
                Text { text: qsTr("API Key"); font.family: Theme.fontSans; font.pixelSize: Theme.textSm; color: Theme.textSecondary }
                AppTextField {
                    Layout.fillWidth: true
                    passwordField: true
                    monospace: true
                    placeholderText: root.draftProvider === "custom" ? qsTr("sk-... (optional)") : "sk-..."
                    text: root.draftApiKey
                    onTextEdited: root.draftApiKey = text
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.s2

                AppButton {
                    buttonSize: "sm"
                    variant: "secondary"
                    iconName: Icons.zap
                    loading: !!Settings.testingConnection
                    text: qsTr("Test Connection")
                    onClicked: {
                        if (root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
                            root.customUrlMissing = true
                            return
                        }
                        Workbench.testModelConnection(root.draftProvider, root.draftModel, root.draftBaseUrl, root.draftApiKey, root.draftApiFormat)
                    }
                }

                Item { Layout.fillWidth: true }

                AppButton {
                    buttonSize: "sm"
                    variant: "ghost"
                    iconName: Icons.flask
                    text: qsTr("Use Offline Mock Mode")
                    onClicked: {
                        root.draftProvider = "mock"
                        root.draftModel = "mock-model"
                        root.draftBaseUrl = ""
                        root.draftApiKey = ""
                        root.customUrlMissing = false
                        root.stepIndex = 3
                    }
                }
            }

            Rectangle {
                visible: !!(Settings.connectionTestResult && Settings.connectionTestResult.length > 0)
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                implicitHeight: visible ? wizConnRow.implicitHeight + Theme.s2 * 2 : 0
                radius: Theme.radiusMd + 2
                clip: true
                color: (Settings.connectionTestOk === true) ? Theme.successSubtle : Theme.dangerSubtle
                border.color: Theme.alpha((Settings.connectionTestOk === true) ? Theme.success : Theme.danger, 0.35)
                border.width: 1

                RowLayout {
                    id: wizConnRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: Theme.s2 + 2
                    anchors.rightMargin: Theme.s2 + 2
                    spacing: Theme.s2

                    Icon {
                        name: (Settings.connectionTestOk === true) ? Icons.circleCheck : Icons.circleAlert
                        size: 14
                        color: (Settings.connectionTestOk === true) ? Theme.success : Theme.danger
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: Settings.connectionTestResult || ""
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textXs
                        color: (Settings.connectionTestOk === true) ? Theme.success : Theme.danger
                        wrapMode: Text.Wrap
                        maximumLineCount: 4
                        elide: Text.ElideRight
                    }
                }
            }

            Item { Layout.fillHeight: true }
        }

        // STEP 4: Safety & License
        ColumnLayout {
            visible: root.stepIndex === 3
            anchors.fill: parent
            spacing: Theme.s3

            Text {
                text: qsTr("Select Default Hardware Safety Interlock")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textBase
                font.weight: Theme.weightSemiBold
                color: Theme.textPrimary
            }

            SegmentedControl {
                Layout.fillWidth: true
                currentValue: root.draftMode
                items: [
                    { value: "interactive", label: qsTr("Interactive (Recommended)"), icon: Icons.shieldAlert },
                    { value: "auto_safe",   label: qsTr("Auto-Safe"), icon: Icons.shieldCheck },
                    { value: "read_only",   label: qsTr("Read-Only"), icon: Icons.lock }
                ]
                onActivated: function(val) { root.draftMode = val }
            }

            Card {
                Layout.fillWidth: true
                iconName: Icons.keyRound
                title: qsTr("Trial & License")
                Text {
                    Layout.fillWidth: true
                    text: License.status === "active"
                        ? qsTr("Active %1 license verified.").arg(License.tier || "Pro")
                        : qsTr("Your 14-day Pro Trial is active (%1 days remaining). You can activate a license key anytime in Settings.").arg(License.trialDaysRemaining || 14)
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                    wrapMode: Text.WordWrap
                }
            }

            Item { Layout.fillHeight: true }
        }
    }

    footer: [
        Pill {
            hue: Theme.hueViolet
            text: qsTr("Step %1 of 4").arg(root.stepIndex + 1)
            compact: true
        },
        Item { Layout.fillWidth: true },
        AppButton {
            visible: root.stepIndex > 0
            variant: "secondary"
            text: qsTr("Back")
            onClicked: root.stepIndex--
        },
        AppButton {
            variant: "ghost"
            text: qsTr("Skip")
            onClicked: {
                Settings.firstRunCompleted = true
                root.close()
            }
        },
        GradientButton {
            iconName: root.stepIndex < 3 ? Icons.chevronRight : Icons.check
            text: root.stepIndex < 3 ? qsTr("Next") : qsTr("Finish Setup")
            onClicked: {
                if (root.stepIndex < 3) {
                    if (root.stepIndex === 2 && root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
                        root.customUrlMissing = true
                        return
                    }
                    root.stepIndex++
                } else {
                    if (root.selectedDir.trim().length > 0) {
                        Workbench.openProject(root.selectedDir)
                    }
                    Workbench.applyModelConfig(root.draftProvider, root.draftModel, root.draftBaseUrl, root.draftApiKey, true, root.draftApiFormat)
                    Workbench.setInterlockMode(root.draftMode)
                    Settings.firstRunCompleted = true
                    root.completed()
                    root.close()
                }
            }
        }
    ]
}
