pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import McuStudio
import "../components"

AppDialog {
    id: root

    signal toastRequested(string message, string level)
    signal openSettingsRequested(string section)
    signal openLicenseRequested()

    property string activeTab: "api" // "api" | "account"
    property string promptReason: ""

    property string draftProvider: Settings.provider || "deepseek"
    property string draftModel: Settings.model || ""
    property string draftBaseUrl: Settings.baseUrl || ""
    property string draftApiFormat: Settings.apiFormat || "openai"
    property string draftReasoningEffort: Settings.reasoningEffort || "auto"
    property string draftApiKey: Settings.apiKey || ""
    property bool draftRememberKey: Settings.rememberKey !== undefined ? Settings.rememberKey : true

    property string draftEmail: Settings.accountEmail || ""
    property string draftGatewayUrl: Settings.accountGatewayUrl || "https://api.mcuharness.dev/v1"
    property string draftAccountToken: ""
    property string draftAccountModel: Settings.model || ""

    property string validationError: ""

    readonly property var providerPresets: [
        { id: "deepseek",   name: "DeepSeek",         defaultModel: "deepseek-chat" },
        { id: "openai",     name: "OpenAI",           defaultModel: "gpt-4o" },
        { id: "qwen",       name: "Qwen",             defaultModel: "qwen-plus" },
        { id: "openrouter", name: "OpenRouter",       defaultModel: "anthropic/claude-3.7-sonnet" },
        { id: "anthropic",  name: "Anthropic",        defaultModel: "claude-sonnet-4-20250514" },
        { id: "gemini",     name: "Gemini",           defaultModel: "gemini-2.5-flash" },
        { id: "ollama",     name: "Ollama",           defaultModel: "qwen2.5-coder:14b" },
        { id: "vllm",       name: "vLLM",             defaultModel: "default" },
        { id: "custom",     name: qsTr("Custom API"), defaultModel: "default" }
    ]

    function openWithTab(tab, reason) {
        activeTab = (tab === "account") ? "account" : "api"
        promptReason = reason ? String(reason) : ""
        validationError = ""
        draftProvider = (Settings.provider && Settings.provider !== "mock" && Settings.provider !== "unconfigured")
            ? Settings.provider
            : "deepseek"
        draftModel = Settings.model || ""
        draftBaseUrl = Settings.baseUrl || ""
        draftApiFormat = Settings.apiFormat || "openai"
        draftReasoningEffort = Settings.reasoningEffort || "auto"
        draftApiKey = Settings.apiKey || ""
        draftRememberKey = Settings.rememberKey !== undefined ? Settings.rememberKey : true
        draftEmail = Settings.accountEmail || ""
        draftGatewayUrl = Settings.accountGatewayUrl || "https://api.mcuharness.dev/v1"
        draftAccountToken = Settings.apiKey || ""
        draftAccountModel = Settings.model || ""
        open()
    }

    function submitPrimary() {
        validationError = ""
        if (activeTab === "account") {
            Workbench.signInAccount(
                root.draftEmail,
                root.draftGatewayUrl,
                root.draftAccountToken,
                root.draftAccountModel,
                root.draftApiFormat
            )
            return
        }
        if (root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
            validationError = qsTr("Please enter an http(s):// Base URL for Custom API")
            return
        }
        var provMeta = null
        for (var i = 0; i < root.providerPresets.length; ++i) {
            if (root.providerPresets[i].id === root.draftProvider) {
                provMeta = root.providerPresets[i]
                break
            }
        }
        var needsRemoteKey = root.draftProvider === "openai"
            || root.draftProvider === "deepseek"
            || root.draftProvider === "qwen"
            || root.draftProvider === "openrouter"
            || root.draftProvider === "anthropic"
            || root.draftProvider === "gemini"
        if (needsRemoteKey && root.draftApiKey.trim().length === 0) {
            validationError = qsTr("Please enter an API key for %1, or switch to Ollama / vLLM / Custom API.").arg(provMeta ? provMeta.name : root.draftProvider)
            return
        }
        Workbench.applyModelConfig(
            root.draftProvider,
            root.draftModel,
            root.draftBaseUrl,
            root.draftApiKey,
            root.draftRememberKey,
            root.draftApiFormat,
            Settings.extraHeaders || "",
            root.draftReasoningEffort
        )
    }

    Connections {
        target: Workbench
        function onModelConfigApplied(ok, error) {
            if (!root.opened) return
            if (ok) {
                root.validationError = ""
                root.toastRequested(
                    root.activeTab === "account"
                        ? qsTr("Signed in & AI connected")
                        : qsTr("AI model connected"),
                    "success"
                )
                root.close()
            } else {
                root.validationError = error && error.length > 0
                    ? error
                    : qsTr("Failed to connect AI model")
            }
        }
    }

    dialogWidth: 660
    iconName: Icons.sparkles
    iconColor: Theme.hueViolet
    title: qsTr("Connect AI Model or Account")
    subtitle: qsTr("Hardware tools work offline; connect a model API or sign in to enable AI chat and skills")

    // Info callout when triggered by unconfigured chat attempt
    Rectangle {
        visible: root.promptReason.length > 0
        Layout.fillWidth: true
        implicitHeight: reasonRow.implicitHeight + Theme.s2 * 2
        radius: Theme.radiusMd + 2
        color: Theme.accentSubtle
        border.color: Theme.alpha(Theme.accent, 0.35)
        border.width: 1

        RowLayout {
            id: reasonRow
            anchors.fill: parent
            anchors.margins: Theme.s2
            spacing: Theme.s2

            Icon {
                name: Icons.info
                size: 14
                color: Theme.accent
            }

            Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: qsTr("AI chat & skill automation require an API endpoint or account session (%1).").arg(root.promptReason)
                font.family: Theme.fontSans
                font.pixelSize: Theme.textXs
                color: Theme.textPrimary
                wrapMode: Text.Wrap
                maximumLineCount: 5
                elide: Text.ElideRight
            }
        }
    }

    // Mode Switcher
    SegmentedControl {
        Layout.fillWidth: true
        currentValue: root.activeTab
        items: [
            { value: "api",     label: qsTr("Connect API / Custom Endpoint"), icon: Icons.plugZap },
            { value: "account", label: qsTr("Sign In with Account"),         icon: Icons.user }
        ]
        onActivated: function(val) {
            root.activeTab = val
            root.validationError = ""
        }
    }

    // TAB 1: Connect API Key or Third-Party Custom Endpoint
    ColumnLayout {
        visible: root.activeTab === "api"
        Layout.fillWidth: true
        spacing: Theme.s3

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.s1 + 2

            Text {
                text: qsTr("Provider")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                font.weight: Theme.weightMedium
                color: Theme.textSecondary
            }

            Flow {
                Layout.fillWidth: true
                spacing: Theme.s1 + 2

                Repeater {
                    model: root.providerPresets

                    delegate: Rectangle {
                        id: pChip
                        required property var modelData
                        readonly property bool selected: root.draftProvider === modelData.id

                        implicitWidth: pChipRow.implicitWidth + Theme.s3
                        implicitHeight: 28
                        radius: Theme.radiusMd + 2
                        color: selected
                            ? Theme.accentSubtle
                            : (pChipHover.hovered ? Theme.bgHover : Theme.bgElevated)
                        border.color: selected ? Theme.accent : Theme.borderSubtle
                        border.width: selected ? 1.5 : 1

                        HoverHandler { id: pChipHover; cursorShape: Qt.PointingHandCursor }
                        TapHandler {
                            onTapped: {
                                root.draftProvider = pChip.modelData.id
                                if (pChip.modelData.id === "anthropic") root.draftApiFormat = "anthropic"
                                else if (pChip.modelData.id === "gemini") root.draftApiFormat = "gemini"
                                else if (pChip.modelData.id !== "custom") root.draftApiFormat = "openai"
                                root.validationError = ""
                                if (root.draftModel.length === 0 || root.providerPresets.some(function(p) { return p.defaultModel === root.draftModel })) {
                                    root.draftModel = pChip.modelData.id === "custom" ? "" : pChip.modelData.defaultModel
                                }
                            }
                        }

                        RowLayout {
                            id: pChipRow
                            anchors.centerIn: parent
                            spacing: Theme.s1 + 1

                            Icon {
                                visible: pChip.modelData.id === "custom"
                                name: Icons.plugZap
                                size: 12
                                color: pChip.selected ? Theme.accent : Theme.hueCyan
                            }

                            Text {
                                text: pChip.modelData.name
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                font.weight: pChip.selected ? Theme.weightSemiBold : Theme.weightMedium
                                color: pChip.selected ? Theme.accent : Theme.textPrimary
                            }
                        }
                    }
                }
            }
        }

        RowLayout {
            visible: root.draftProvider === "custom" || root.draftBaseUrl.trim().length > 0
            Layout.fillWidth: true
            spacing: Theme.s3

            Text {
                text: qsTr("Compatibility Protocol")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                color: Theme.textSecondary
            }

            SegmentedControl {
                objectName: "customApiFormatControl"
                Layout.fillWidth: true
                compact: true
                currentValue: root.draftApiFormat
                items: [
                    { value: "openai",           label: qsTr("OpenAI") },
                    { value: "openai_responses", label: qsTr("Responses") },
                    { value: "anthropic",        label: qsTr("Anthropic") },
                    { value: "gemini",           label: qsTr("Gemini") }
                ]
                onActivated: function(val) {
                    root.draftApiFormat = val
                    if (root.draftProvider !== "custom") {
                        var isOpenAiPreset = (root.draftProvider !== "anthropic" && root.draftProvider !== "gemini")
                        var matchesPreset = (val === root.draftProvider) || (isOpenAiPreset && (val === "openai" || val === "openai_responses"))
                        if (!matchesPreset) {
                            root.draftProvider = "custom"
                        }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3

            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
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
                    clearable: true
                    placeholderText: root.draftProvider === "custom" && root.draftApiFormat === "anthropic"
                        ? "https://claude-proxy.example.com"
                        : (root.draftProvider === "custom" && root.draftApiFormat === "gemini"
                            ? "https://gemini-proxy.example.com"
                            : "https://api.example.com/v1")
                    text: root.draftBaseUrl
                    onTextEdited: {
                        root.draftBaseUrl = text
                        root.validationError = ""
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: Theme.s1

                Text {
                    text: qsTr("Model ID")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    AppTextField {
                        Layout.fillWidth: true
                        monospace: true
                        placeholderText: root.draftProvider === "custom" ? "default" : "deepseek-chat"
                        text: root.draftModel
                        onTextEdited: root.draftModel = text
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Icons.refresh
                        loading: !!Settings.fetchingModels
                        text: qsTr("Fetch")
                        onClicked: {
                            if (root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
                                root.validationError = qsTr("Please enter an http(s):// Base URL for Custom API")
                                return
                            }
                            Workbench.fetchProviderModels(root.draftProvider, root.draftBaseUrl, root.draftApiKey, root.draftApiFormat, Settings.extraHeaders || "")
                        }
                    }
                }
            }
        }

        AppComboBox {
            visible: !!(Settings.fetchedModels && Settings.fetchedModels.length > 0)
            Layout.fillWidth: true
            model: Settings.fetchedModels || []
            onActivated: root.draftModel = currentText
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.s1

            Text {
                text: qsTr("API Key")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                color: Theme.textSecondary
            }

            AppTextField {
                Layout.fillWidth: true
                passwordField: true
                monospace: true
                placeholderText: root.draftProvider === "custom" || root.draftProvider === "ollama" || root.draftProvider === "vllm"
                    ? qsTr("sk-... (optional for keyless local endpoints)")
                    : "sk-..."
                text: root.draftApiKey
                onTextEdited: {
                    root.draftApiKey = text
                    root.validationError = ""
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3

            Text {
                text: qsTr("Reasoning Effort")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                color: Theme.textSecondary
            }

            SegmentedControl {
                Layout.fillWidth: true
                compact: true
                currentValue: root.draftReasoningEffort
                items: [
                    { value: "auto",   label: qsTr("Auto") },
                    { value: "off",    label: qsTr("Off") },
                    { value: "low",    label: qsTr("Low") },
                    { value: "medium", label: qsTr("Med") },
                    { value: "high",   label: qsTr("High") }
                ]
                onActivated: function(val) { root.draftReasoningEffort = val }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2

            AppCheckBox {
                text: qsTr("Remember key securely (0600 config)")
                checked: root.draftRememberKey
                onToggled: root.draftRememberKey = checked
            }

            Item { Layout.fillWidth: true }

            AppButton {
                buttonSize: "sm"
                variant: "secondary"
                iconName: Icons.zap
                loading: !!Settings.testingConnection
                text: qsTr("Test Connection")
                onClicked: {
                    if (root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
                        root.validationError = qsTr("Please enter an http(s):// Base URL for Custom API")
                        return
                    }
                    Workbench.testModelConnection(root.draftProvider, root.draftModel, root.draftBaseUrl, root.draftApiKey, root.draftApiFormat, Settings.extraHeaders || "")
                }
            }
        }

        Rectangle {
            objectName: "dialogConnTestBanner"
            visible: !!(Settings.connectionTestResult && Settings.connectionTestResult.length > 0)
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            implicitHeight: visible ? dlgConnRow.implicitHeight + Theme.s2 * 2 : 0
            radius: Theme.radiusMd + 2
            clip: true
            color: (Settings.connectionTestOk === true) ? Theme.successSubtle : Theme.dangerSubtle
            border.color: Theme.alpha((Settings.connectionTestOk === true) ? Theme.success : Theme.danger, 0.35)
            border.width: 1

            RowLayout {
                id: dlgConnRow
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
                    maximumLineCount: 5
                    elide: Text.ElideRight
                }
            }
        }
    }

    // TAB 2: Account Sign-In
    ColumnLayout {
        visible: root.activeTab === "account"
        Layout.fillWidth: true
        spacing: Theme.s3

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: accHeroRow.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgElevated
            border.color: Theme.borderSubtle
            border.width: 1

            RowLayout {
                id: accHeroRow
                anchors.fill: parent
                anchors.margins: Theme.s3
                spacing: Theme.s3

                AgentOrb {
                    size: 36
                    animated: false
                    icon: Icons.user
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        Text {
                            text: Settings.accountSignedIn
                                ? qsTr("Signed in as %1").arg(Settings.accountEmail)
                                : qsTr("Workspace Account Sign-In")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textBase
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                        }

                        Pill {
                            dot: true
                            compact: true
                            hue: Settings.accountSignedIn ? Theme.hueEmerald : Theme.hueSlate
                            text: Settings.accountSignedIn ? qsTr("Active") : qsTr("Signed Out")
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Authenticate via your team or cloud gateway account to bind model routing automatically.")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textSm
                        color: Theme.textSecondary
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3

            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: Theme.s1

                Text {
                    text: qsTr("Account Email")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                }

                AppTextField {
                    Layout.fillWidth: true
                    placeholderText: "engineer@company.com"
                    text: root.draftEmail
                    onTextEdited: {
                        root.draftEmail = text
                        root.validationError = ""
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: Theme.s1

                Text {
                    text: qsTr("Account Gateway URL")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                }

                AppTextField {
                    Layout.fillWidth: true
                    monospace: true
                    placeholderText: "https://api.mcuharness.dev/v1"
                    text: root.draftGatewayUrl
                    onTextEdited: {
                        root.draftGatewayUrl = text
                        root.validationError = ""
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3

            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 2
                spacing: Theme.s1

                Text {
                    text: qsTr("Access Token / Credential")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                }

                AppTextField {
                    Layout.fillWidth: true
                    passwordField: true
                    monospace: true
                    placeholderText: "pat-... / sk-..."
                    text: root.draftAccountToken
                    onTextEdited: {
                        root.draftAccountToken = text
                        root.validationError = ""
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: Theme.s1

                Text {
                    text: qsTr("Default Model (Optional)")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    color: Theme.textSecondary
                }

                AppTextField {
                    Layout.fillWidth: true
                    monospace: true
                    placeholderText: "deepseek-chat"
                    text: root.draftAccountModel
                    onTextEdited: root.draftAccountModel = text
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s3

            Text {
                text: qsTr("Compatibility Protocol")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                color: Theme.textSecondary
            }

            SegmentedControl {
                objectName: "accountApiFormatControl"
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

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2

            AppButton {
                buttonSize: "sm"
                variant: "secondary"
                iconName: Icons.keyRound
                text: qsTr("Offline License...")
                onClicked: {
                    root.close()
                    root.openLicenseRequested()
                }
            }

            Item { Layout.fillWidth: true }

            AppButton {
                visible: Settings.accountSignedIn
                buttonSize: "sm"
                variant: "danger"
                text: qsTr("Sign Out")
                onClicked: {
                    Workbench.signOutAccount()
                    root.draftAccountToken = ""
                    root.toastRequested(qsTr("Signed out from account"), "info")
                }
            }
        }
    }

    // Validation Feedback Banner
    Rectangle {
        visible: root.validationError.length > 0
        Layout.fillWidth: true
        implicitHeight: valRow.implicitHeight + Theme.s2 * 2
        radius: Theme.radiusMd + 2
        color: Theme.dangerSubtle
        border.color: Theme.alpha(Theme.danger, 0.4)
        border.width: 1

        RowLayout {
            id: valRow
            anchors.fill: parent
            anchors.margins: Theme.s2
            spacing: Theme.s2

            Icon {
                name: Icons.circleAlert
                size: 14
                color: Theme.danger
            }

            Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: root.validationError
                font.family: Theme.fontSans
                font.pixelSize: Theme.textXs
                color: Theme.danger
                wrapMode: Text.Wrap
                maximumLineCount: 5
                elide: Text.ElideRight
            }
        }
    }

    footer: [
        AppButton {
            buttonSize: "sm"
            variant: "ghost"
            iconName: Icons.flask
            text: qsTr("Offline Mock Mode")
            onClicked: Workbench.applyModelConfig("mock", "mock-model", "", "", false, "openai", "")
        },
        AppButton {
            buttonSize: "sm"
            variant: "ghost"
            iconName: Icons.settings2
            text: qsTr("Advanced Settings")
            onClicked: {
                root.close()
                root.openSettingsRequested("model")
            }
        },
        Item { Layout.fillWidth: true },
        AppButton {
            variant: "secondary"
            text: qsTr("Cancel")
            onClicked: root.close()
        },
        GradientButton {
            iconName: root.activeTab === "account" ? Icons.user : Icons.check
            text: root.activeTab === "account" ? qsTr("Sign In & Connect") : qsTr("Connect & Enable AI")
            onClicked: root.submitPrimary()
        }
    ]
}
