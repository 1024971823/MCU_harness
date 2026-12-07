pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root

    signal openLicenseRequested()
    signal openUpdateRequested()
    signal openAboutRequested()
    signal openAiConnectRequested(string tab)
    signal openToast(string message, string level)

    property string activeSection: "general"
    property string searchFilter: ""

    property string draftProvider: Settings.provider || "mock"
    property string draftModel: Settings.model || ""
    property string draftBaseUrl: Settings.baseUrl || ""
    property string draftApiFormat: Settings.apiFormat || "openai"
    property string draftReasoningEffort: Settings.reasoningEffort || "auto"
    property string draftThinkingBudget: String(Settings.thinkingBudget || 0)
    property string draftExtraHeaders: Settings.extraHeaders || ""
    property string draftApiKey: Settings.apiKey || ""
    property bool draftRememberKey: Settings.rememberKey !== undefined ? Settings.rememberKey : true

    function syncDraftFromSettings() {
        draftProvider = (Settings.provider && Settings.provider !== "unconfigured") ? Settings.provider : "deepseek"
        draftModel = Settings.model || ""
        draftBaseUrl = Settings.baseUrl || ""
        draftApiFormat = Settings.apiFormat || "openai"
        draftReasoningEffort = Settings.reasoningEffort || "auto"
        draftThinkingBudget = String(Settings.thinkingBudget || 0)
        draftExtraHeaders = Settings.extraHeaders || ""
        draftApiKey = Settings.apiKey || ""
        draftRememberKey = Settings.rememberKey !== undefined ? Settings.rememberKey : true
    }

    Component.onCompleted: syncDraftFromSettings()
    onVisibleChanged: if (visible) syncDraftFromSettings()

    Connections {
        target: Settings
        function onProviderChanged() { root.draftProvider = (Settings.provider && Settings.provider !== "unconfigured") ? Settings.provider : "deepseek" }
        function onModelChanged() { root.draftModel = Settings.model || "" }
        function onBaseUrlChanged() { root.draftBaseUrl = Settings.baseUrl || "" }
        function onApiFormatChanged() { root.draftApiFormat = Settings.apiFormat || "openai" }
        function onReasoningEffortChanged() { root.draftReasoningEffort = Settings.reasoningEffort || "auto" }
        function onThinkingBudgetChanged() { root.draftThinkingBudget = String(Settings.thinkingBudget || 0) }
        function onExtraHeadersChanged() { root.draftExtraHeaders = Settings.extraHeaders || "" }
        function onApiKeyChanged() { root.draftApiKey = Settings.apiKey || "" }
        function onRememberKeyChanged() { root.draftRememberKey = Settings.rememberKey !== undefined ? Settings.rememberKey : true }
    }

    Connections {
        target: Workbench
        function onModelConfigApplied(ok, error) {
            if (!root.visible) return
            if (ok) {
                root.openToast(qsTr("Model configuration applied"), "success")
            } else {
                root.openToast(error && error.length > 0 ? error : qsTr("Failed to apply model configuration"), "danger")
            }
        }
    }

    readonly property var sections: [
        { id: "general",    icon: Icons.settings2, label: qsTr("General"),               hue: Theme.hueSlate },
        { id: "appearance", icon: Icons.moon,      label: qsTr("Appearance"),            hue: Theme.hueViolet },
        { id: "language",   icon: Icons.languages, label: qsTr("Language"),              hue: Theme.hueCyan },
        { id: "model",      icon: Icons.sparkles,  label: qsTr("AI Model"),              hue: Theme.accent },
        { id: "account",    icon: Icons.user,      label: qsTr("Account"),               hue: Theme.hueIndigo },
        { id: "hardware",   icon: Icons.hardware,  label: qsTr("Hardware"),              hue: Theme.hueAmber },
        { id: "safety",     icon: Icons.shield,    label: qsTr("Safety Interlock"),      hue: Theme.hueEmerald },
        { id: "updates",    icon: Icons.download,  label: qsTr("Updates"),               hue: Theme.hueSky },
        { id: "privacy",    icon: Icons.fileDown,  label: qsTr("Privacy & Diagnostics"), hue: Theme.hueRose },
        { id: "license",    icon: Icons.keyRound,  label: qsTr("License"),               hue: Theme.hueIndigo },
        { id: "about",      icon: Icons.info,      label: qsTr("About"),                 hue: Theme.hueSlate }
    ]

    readonly property var providers: [
        { id: "openai",     name: "OpenAI",         defaultModel: "gpt-4o",                      hint: "api.openai.com/v1",                      needsKey: true },
        { id: "deepseek",   name: "DeepSeek",       defaultModel: "deepseek-chat",               hint: "api.deepseek.com/v1",                    needsKey: true },
        { id: "qwen",       name: "Qwen",           defaultModel: "qwen-plus",                   hint: "dashscope.aliyuncs.com/compatible-mode", needsKey: true },
        { id: "openrouter", name: "OpenRouter",     defaultModel: "anthropic/claude-3.7-sonnet", hint: "openrouter.ai/api/v1",                   needsKey: true },
        { id: "anthropic",  name: "Anthropic",      defaultModel: "claude-sonnet-4-20250514",    hint: "api.anthropic.com",                      needsKey: true },
        { id: "gemini",     name: "Gemini",         defaultModel: "gemini-2.5-flash",            hint: "generativelanguage.googleapis.com",      needsKey: true },
        { id: "ollama",     name: "Ollama",         defaultModel: "qwen2.5-coder:14b",           hint: "127.0.0.1:11434/v1",                     needsKey: false },
        { id: "vllm",       name: "vLLM",           defaultModel: "default",                     hint: "127.0.0.1:8000/v1",                      needsKey: false },
        { id: "mock",       name: "Mock (Offline)", defaultModel: "mock-model",                  hint: "Local demo simulation",                  needsKey: false }
    ]

    function normalizedSection() {
        if (activeSection === "project") return "general"
        if (activeSection === "interlock") return "safety"
        return activeSection
    }

    function sectionVisible(secId) {
        return searchFilter.trim().length > 0 || normalizedSection() === secId
    }

    function resolvedEndpointPreview() {
        var raw = root.draftBaseUrl.trim().replace(/\/+$/, "")
        if (raw.length === 0) return ""
        var fmt = (root.draftProvider === "anthropic" || root.draftProvider === "gemini")
            ? root.draftProvider
            : (root.draftApiFormat || "openai")
        if (fmt === "anthropic") {
            if (raw.endsWith("/v1/messages")) raw = raw.slice(0, -12)
            else if (raw.endsWith("/messages")) raw = raw.slice(0, -9)
            else if (raw.endsWith("/v1")) raw = raw.slice(0, -3)
            raw = raw.replace(/\/+$/, "")
            return raw + "/v1/messages"
        }
        if (fmt === "gemini") {
            if (raw.endsWith("/v1beta/models")) raw = raw.slice(0, -14)
            else if (raw.endsWith("/v1beta")) raw = raw.slice(0, -7)
            raw = raw.replace(/\/+$/, "")
            var mdl = root.draftModel.trim().length > 0 ? root.draftModel.trim() : "gemini-2.5-flash"
            return raw + "/v1beta/models/" + mdl + ":streamGenerateContent"
        }
        if (fmt === "openai_responses") {
            if (raw.endsWith("/responses")) raw = raw.slice(0, -10)
            else if (raw.endsWith("/chat/completions")) raw = raw.slice(0, -17)
            raw = raw.replace(/\/+$/, "")
            if (!/^https?:\/\/[^/]+\/.+/.test(raw)) raw = raw + "/v1"
            return raw + "/responses"
        }
        if (raw.endsWith("/chat/completions")) {
            raw = raw.slice(0, -17).replace(/\/+$/, "")
        }
        return raw + "/chat/completions"
    }

    function baseUrlPlaceholder() {
        if (root.draftProvider === "custom") {
            if (root.draftApiFormat === "anthropic") return "https://claude-proxy.example.com"
            if (root.draftApiFormat === "gemini") return "https://gemini-proxy.example.com"
            return "https://api.example.com/v1"
        }
        if (root.draftProvider === "anthropic") return "https://api.anthropic.com"
        if (root.draftProvider === "gemini") return "https://generativelanguage.googleapis.com"
        return "https://api.openai.com/v1"
    }

    FolderDialog {
        id: projPicker
        title: qsTr("Select Embedded Firmware Project")
        onAccepted: {
            Workbench.openProject(selectedFolder)
            root.openToast(qsTr("Project switched"), "success")
        }
    }

    FileDialog {
        id: diagExportDlg
        title: qsTr("Export Diagnostics Bundle")
        fileMode: FileDialog.SaveFile
        nameFilters: [qsTr("Zip archives (*.zip)")]
        onAccepted: {
            Diagnostics.exportBundle(selectedFile)
            root.openToast(qsTr("Diagnostics bundle exported"), "success")
        }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // Left Settings Navigation Rail (Refined Aurora Rail Items)
        Rectangle {
            Layout.fillHeight: true
            Layout.preferredWidth: 232
            color: Theme.bgSidebar

            Divider {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                orientation: Qt.Vertical
                width: 1
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: Theme.s3
                spacing: Theme.s1

                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: Theme.s2
                    Layout.bottomMargin: Theme.s2
                    spacing: Theme.s2

                    IconChip {
                        icon: Icons.settings
                        hue: Theme.accent
                        size: 26
                        iconSize: 14
                    }

                    Text {
                        text: qsTr("Settings")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textLg
                        font.weight: Theme.weightSemiBold
                        color: Theme.textPrimary
                    }
                }

                Repeater {
                    model: root.sections

                    delegate: Rectangle {
                        id: secBtn
                        required property var modelData
                        readonly property bool selected: root.normalizedSection() === modelData.id && root.searchFilter.trim().length === 0

                        Layout.fillWidth: true
                        implicitHeight: 36
                        radius: Theme.radiusLg
                        color: selected
                            ? Theme.alpha(modelData.hue, Theme.isDark ? 0.14 : 0.10)
                            : (secHover.hovered ? Theme.bgHover : "transparent")
                        border.color: selected ? Theme.alpha(modelData.hue, 0.35) : "transparent"
                        border.width: selected ? 1 : 0

                        Behavior on color {
                            ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
                        }

                        HoverHandler {
                            id: secHover
                            cursorShape: Qt.PointingHandCursor
                        }
                        TapHandler {
                            onTapped: {
                                root.searchFilter = ""
                                root.activeSection = secBtn.modelData.id
                            }
                        }

                        // Active left pill indicator
                        Rectangle {
                            visible: secBtn.selected
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 3
                            width: 3
                            height: 18
                            radius: 2
                            color: secBtn.modelData.hue
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.s3
                            anchors.rightMargin: Theme.s2
                            spacing: Theme.s2 + 2

                            Icon {
                                name: secBtn.modelData.icon
                                size: 15
                                color: secBtn.selected ? secBtn.modelData.hue : (secHover.hovered ? Theme.textPrimary : Theme.textSecondary)
                            }

                            Text {
                                Layout.fillWidth: true
                                text: secBtn.modelData.label
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textBase
                                font.weight: secBtn.selected ? Theme.weightSemiBold : Theme.weightMedium
                                color: secBtn.selected ? Theme.textPrimary : (secHover.hovered ? Theme.textPrimary : Theme.textSecondary)
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                visible: secBtn.selected
                                Layout.preferredWidth: 6
                                Layout.preferredHeight: 6
                                radius: 3
                                color: secBtn.modelData.hue
                            }
                        }
                    }
                }

                Item { Layout.fillHeight: true }
            }
        }

        // Right Settings Content Area
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Live Search Bar
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 58
                color: Theme.bgCanvas

                SearchField {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: Theme.s6
                    anchors.rightMargin: Theme.s6
                    placeholderText: qsTr("Search all settings (e.g. theme, thinking, plugins, key, baudrate, interlock, license)...")
                    text: root.searchFilter
                    onTextEdited: root.searchFilter = text
                    onCleared: root.searchFilter = ""
                }

                Divider {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 1
                }
            }

            ScrollView {
                id: scroll
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                ScrollBar.vertical: AppScrollBar {}
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                Item {
                    width: scroll.availableWidth
                    implicitHeight: settingsCol.implicitHeight + Theme.s6 * 2

                    ColumnLayout {
                        id: settingsCol
                        anchors.top: parent.top
                        anchors.topMargin: Theme.s5
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: Theme.s6
                        anchors.rightMargin: Theme.s6
                        Layout.maximumWidth: 840
                        spacing: Theme.s5

                        // 1. GENERAL (Project & Telemetry)
                        Card {
                            visible: root.sectionVisible("general")
                            Layout.fillWidth: true
                            iconName: Icons.settings2
                            title: qsTr("General")

                            SettingRow {
                                title: qsTr("Active Embedded Project")
                                description: (Workbench.target && Workbench.target.projectDir) ? Workbench.target.projectDir : qsTr("No project directory selected")
                                keywords: "project folder directory workspace"
                                filterText: root.searchFilter

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    iconName: Icons.folderOpen
                                    text: qsTr("Browse...")
                                    onClicked: projPicker.open()
                                }
                            }

                            SettingRow {
                                title: qsTr("Auto-Refresh Hardware Telemetry")
                                description: qsTr("Poll probe, RTT/UART counts, and DWARF Live Watch on a background interval")
                                keywords: "telemetry refresh poll watch rtt"
                                filterText: root.searchFilter

                                AppSwitch {
                                    checked: Settings.autoRefresh !== undefined ? Settings.autoRefresh : true
                                    onToggled: Settings.autoRefresh = checked
                                }
                            }
                        }

                        // 2. APPEARANCE (Theme + Thinking Chain + Enabled Plugins)
                        Card {
                            visible: root.sectionVisible("appearance")
                            Layout.fillWidth: true
                            iconName: Icons.moon
                            title: qsTr("Appearance")
                            subtitle: qsTr("Color scheme, reasoning visibility, and active workbench plugins")

                            SettingRow {
                                title: qsTr("Color Theme")
                                description: qsTr("Applies immediately across all panels, code blocks, and dialogs")
                                keywords: "theme dark light system appearance aurora"
                                filterText: root.searchFilter

                                RowLayout {
                                    spacing: Theme.s3

                                    Repeater {
                                        model: [
                                            { id: "system", label: qsTr("System"), bg: "#09090F", accent: "#7C6CFF", halfLight: true },
                                            { id: "dark",   label: qsTr("Dark"),   bg: "#09090F", accent: "#7C6CFF", halfLight: false },
                                            { id: "light",  label: qsTr("Light"),  bg: "#F7F7FB", accent: "#6D5DF6", halfLight: false }
                                        ]

                                        delegate: Rectangle {
                                            id: swatch
                                            required property var modelData
                                            readonly property bool selected: (Settings.theme || "system") === modelData.id

                                            implicitWidth: 108
                                            implicitHeight: 74
                                            radius: Theme.radiusMd + 2
                                            color: Theme.bgElevated
                                            border.color: selected ? Theme.accent : Theme.border
                                            border.width: selected ? 2 : 1

                                            HoverHandler { cursorShape: Qt.PointingHandCursor }
                                            TapHandler { onTapped: Settings.setTheme(swatch.modelData.id) }

                                            ColumnLayout {
                                                anchors.fill: parent
                                                anchors.margins: Theme.s2
                                                spacing: Theme.s1 + 2

                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    radius: Theme.radiusSm
                                                    color: swatch.modelData.bg
                                                    border.color: Theme.borderSubtle
                                                    border.width: 1

                                                    Rectangle {
                                                        visible: swatch.modelData.halfLight
                                                        anchors.right: parent.right
                                                        anchors.top: parent.top
                                                        anchors.bottom: parent.bottom
                                                        width: parent.width / 2
                                                        color: "#F7F7FB"
                                                    }

                                                    Rectangle {
                                                        x: 6; y: 6
                                                        width: 18; height: 6; radius: 3
                                                        color: swatch.modelData.accent
                                                    }
                                                }

                                                Text {
                                                    Layout.alignment: Qt.AlignHCenter
                                                    text: swatch.modelData.label
                                                    font.family: Theme.fontSans
                                                    font.pixelSize: Theme.textXs
                                                    font.weight: swatch.selected ? Theme.weightSemiBold : Theme.weightMedium
                                                    color: swatch.selected ? Theme.accent : Theme.textPrimary
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            Divider { Layout.fillWidth: true }

                            SettingRow {
                                title: qsTr("Thinking Chain")
                                description: qsTr("Show expandable model reasoning steps inline in assistant turns")
                                keywords: "thinking chain reasoning cot brain stream appearance"
                                filterText: root.searchFilter

                                AppSwitch {
                                    checked: Settings.showThinking
                                    onToggled: Settings.setShowThinking(checked)
                                }
                            }

                            Divider { Layout.fillWidth: true }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Text {
                                    text: qsTr("Enabled Plugins")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textBase
                                    font.weight: Theme.weightMedium
                                    color: Theme.textPrimary
                                }

                                Text {
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    text: qsTr("Choose which built-in plugins appear in the right-hand plugin bar")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textSm
                                    color: Theme.textSecondary
                                    wrapMode: Text.Wrap
                                }

                                Repeater {
                                    model: PluginRegistry.plugins

                                    delegate: SettingRow {
                                        id: pluginRow
                                        required property var modelData
                                        title: modelData.name
                                        description: modelData.description
                                        keywords: "plugin appearance " + modelData.id + " " + modelData.category
                                        filterText: root.searchFilter

                                        RowLayout {
                                            spacing: Theme.s2 + 2

                                            IconChip {
                                                icon: pluginRow.modelData.icon
                                                hue: pluginRow.modelData.hue
                                                size: 26
                                                iconSize: 13
                                            }

                                            AppSwitch {
                                                checked: PluginRegistry.isEnabled(pluginRow.modelData.id)
                                                onToggled: Settings.setPluginEnabled(pluginRow.modelData.id, checked)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // 3. LANGUAGE
                        Card {
                            visible: root.sectionVisible("language")
                            Layout.fillWidth: true
                            iconName: Icons.languages
                            title: qsTr("Language")

                            SettingRow {
                                title: qsTr("Display Language")
                                description: qsTr("Switch interface text live between English and Simplified Chinese")
                                keywords: "language locale english chinese zh_CN i18n"
                                filterText: root.searchFilter

                                SegmentedControl {
                                    currentValue: Settings.language || "en"
                                    items: [
                                        { value: "system", label: qsTr("System") },
                                        { value: "en",     label: "English" },
                                        { value: "zh_CN",  label: "简体中文" }
                                    ]
                                    onActivated: function(val) { Settings.setLanguage(val) }
                                }
                            }
                        }

                        // 4. AI MODEL (9 preset providers + Custom Third-Party API)
                        Card {
                            visible: root.sectionVisible("model")
                            Layout.fillWidth: true
                            iconName: Icons.sparkles
                            title: qsTr("AI Model & Provider")
                            subtitle: qsTr("Configure built-in providers or any third-party OpenAI / Anthropic / Gemini compatible API")

                            GridLayout {
                                Layout.fillWidth: true
                                columns: 3
                                columnSpacing: Theme.s2
                                rowSpacing: Theme.s2

                                Repeater {
                                    model: root.providers

                                    delegate: Rectangle {
                                        id: provCard
                                        required property var modelData
                                        readonly property bool selected: root.draftProvider === modelData.id

                                        Layout.fillWidth: true
                                        Layout.preferredWidth: 1
                                        implicitHeight: provCol.implicitHeight + Theme.s2 * 2 + 4
                                        radius: Theme.radiusMd + 2
                                        color: selected ? Theme.accentSubtle : (provHover.hovered ? Theme.bgHover : Theme.bgElevated)
                                        border.color: selected ? Theme.accent : Theme.borderSubtle
                                        border.width: selected ? 2 : 1

                                        HoverHandler { id: provHover; cursorShape: Qt.PointingHandCursor }
                                        TapHandler {
                                            onTapped: {
                                                root.draftProvider = provCard.modelData.id
                                                if (provCard.modelData.id === "anthropic") root.draftApiFormat = "anthropic"
                                                else if (provCard.modelData.id === "gemini") root.draftApiFormat = "gemini"
                                                else root.draftApiFormat = "openai"
                                                if (root.draftModel.length === 0 || root.providers.some(function(p) { return p.defaultModel === root.draftModel })) {
                                                    root.draftModel = provCard.modelData.defaultModel
                                                }
                                            }
                                        }

                                        ColumnLayout {
                                            id: provCol
                                            anchors.fill: parent
                                            anchors.margins: Theme.s2 + 2
                                            spacing: 2

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: provCard.modelData.name
                                                    font.family: Theme.fontSans
                                                    font.pixelSize: Theme.textSm
                                                    font.weight: Theme.weightSemiBold
                                                    color: Theme.textPrimary
                                                }
                                                Icon {
                                                    visible: provCard.selected
                                                    name: Icons.circleCheck
                                                    size: 13
                                                    color: Theme.accent
                                                }
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                text: provCard.modelData.hint
                                                font.family: Theme.fontMono
                                                font.pixelSize: 10
                                                color: Theme.textMuted
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }
                                }
                            }

                            // Dedicated full-width Custom Third-Party API Card
                            Rectangle {
                                id: customApiCard
                                readonly property bool selected: root.draftProvider === "custom"

                                Layout.fillWidth: true
                                implicitHeight: customCardRow.implicitHeight + Theme.s3 * 2
                                radius: Theme.radiusMd + 2
                                color: selected ? Theme.accentSubtle : (customCardHover.hovered ? Theme.bgHover : Theme.bgElevated)
                                border.color: selected ? Theme.accent : Theme.borderSubtle
                                border.width: selected ? 2 : 1

                                HoverHandler { id: customCardHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler {
                                    onTapped: {
                                        root.draftProvider = "custom"
                                        if (root.providers.some(function(p) { return p.defaultModel === root.draftModel })) {
                                            root.draftModel = ""
                                        }
                                    }
                                }

                                RowLayout {
                                    id: customCardRow
                                    anchors.fill: parent
                                    anchors.margins: Theme.s3
                                    spacing: Theme.s3

                                    IconChip {
                                        icon: Icons.plugZap
                                        hue: customApiCard.selected ? Theme.accent : Theme.hueCyan
                                        size: 32
                                        iconSize: 16
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Theme.s2

                                            Text {
                                                text: qsTr("Custom Third-Party API")
                                                font.family: Theme.fontSans
                                                font.pixelSize: Theme.textBase
                                                font.weight: Theme.weightSemiBold
                                                color: Theme.textPrimary
                                            }

                                            Pill {
                                                text: "Chat / Responses / Anthropic / Gemini"
                                                hue: Theme.hueCyan
                                                compact: true
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            text: qsTr("Connect OneAPI, NewAPI, LiteLLM, SiliconFlow, Groq, Together, corporate gateways, or self-hosted endpoints")
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textSm
                                            color: Theme.textSecondary
                                            wrapMode: Text.Wrap
                                        }
                                    }

                                    Icon {
                                        visible: customApiCard.selected
                                        name: Icons.circleCheck
                                        size: 16
                                        color: Theme.accent
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                visible: root.draftProvider === "custom" || root.draftBaseUrl.trim().length > 0
                                spacing: 0

                                SettingRow {
                                    title: qsTr("API Compatibility Protocol")
                                    description: qsTr("Select the wire protocol implemented by your third-party endpoint")
                                    keywords: "protocol format openai responses anthropic gemini custom api"
                                    filterText: root.searchFilter

                                    SegmentedControl {
                                        objectName: "settingsApiFormatControl"
                                        currentValue: root.draftApiFormat
                                        compact: true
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
                            }

                            SettingRow {
                                title: root.draftProvider === "custom" ? qsTr("API Base URL (Required)") : qsTr("Custom Base URL (Optional)")
                                description: root.resolvedEndpointPreview().length > 0
                                    ? qsTr("Resolved endpoint: %1").arg(root.resolvedEndpointPreview())
                                    : (root.draftProvider === "custom"
                                        ? qsTr("Enter full gateway base URL, e.g. https://relay.example.com/v1")
                                        : qsTr("Override endpoint for OpenAI-compatible proxies or local Ollama/vLLM"))
                                keywords: "base url endpoint proxy ollama vllm custom api gateway oneapi"
                                filterText: root.searchFilter

                                AppTextField {
                                    Layout.preferredWidth: 280
                                    monospace: true
                                    clearable: true
                                    placeholderText: root.baseUrlPlaceholder()
                                    text: root.draftBaseUrl
                                    onTextEdited: root.draftBaseUrl = text
                                }
                            }

                            SettingRow {
                                title: qsTr("Model ID")
                                description: qsTr("Leave blank to use provider default, or fetch available models from the endpoint")
                                keywords: "model gpt claude deepseek qwen gemini ollama custom fetch"
                                filterText: root.searchFilter

                                ColumnLayout {
                                    spacing: Theme.s2

                                    RowLayout {
                                        spacing: Theme.s2

                                        AppTextField {
                                            Layout.preferredWidth: 210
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
                                            tooltipText: qsTr("Query /models from configured endpoint")
                                            onClicked: {
                                                if (root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
                                                    root.openToast(qsTr("Please enter an http(s):// Base URL for Custom API"), "danger")
                                                    return
                                                }
                                                Workbench.fetchProviderModels(root.draftProvider, root.draftBaseUrl, root.draftApiKey, root.draftApiFormat, root.draftExtraHeaders)
                                            }
                                        }
                                    }

                                    AppComboBox {
                                        visible: !!(Settings.fetchedModels && Settings.fetchedModels.length > 0)
                                        Layout.preferredWidth: 280
                                        model: Settings.fetchedModels || []
                                        onActivated: root.draftModel = currentText
                                    }
                                }
                            }

                            Rectangle {
                                objectName: "settingsFetchErrorBanner"
                                visible: !!(Settings.fetchedModelsError && Settings.fetchedModelsError.length > 0)
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                implicitHeight: visible ? fetchErrRow.implicitHeight + Theme.s2 * 2 : 0
                                radius: Theme.radiusMd + 2
                                clip: true
                                color: Theme.dangerSubtle
                                border.color: Theme.alpha(Theme.danger, 0.35)
                                border.width: 1

                                RowLayout {
                                    id: fetchErrRow
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: Theme.s3
                                    anchors.rightMargin: Theme.s2
                                    spacing: Theme.s2

                                    Icon {
                                        name: Icons.circleAlert
                                        size: 14
                                        color: Theme.danger
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        text: Settings.fetchedModelsError || ""
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.danger
                                        wrapMode: Text.Wrap
                                        maximumLineCount: 5
                                        elide: Text.ElideRight
                                    }

                                    IconButton {
                                        buttonSize: 22
                                        iconSize: 12
                                        iconName: Icons.copy
                                        tooltipText: qsTr("Copy")
                                        onClicked: Utils.copyToClipboard(Settings.fetchedModelsError || "")
                                    }
                                }
                            }

                            SettingRow {
                                title: qsTr("API Key")
                                description: root.draftProvider === "custom"
                                    ? qsTr("Optional for keyless local relays; stored in 0600 config when 'Remember key' is enabled")
                                    : qsTr("Stored locally in OS keychain / 0600 config when 'Remember key' is enabled")
                                keywords: "api key token secret credentials"
                                filterText: root.searchFilter

                                ColumnLayout {
                                    spacing: Theme.s2

                                    AppTextField {
                                        Layout.preferredWidth: 280
                                        passwordField: true
                                        monospace: true
                                        placeholderText: root.draftProvider === "custom" ? qsTr("sk-... (optional)") : "sk-..."
                                        text: root.draftApiKey
                                        onTextEdited: root.draftApiKey = text
                                    }

                                    AppCheckBox {
                                        text: qsTr("Remember API key securely")
                                        checked: root.draftRememberKey
                                        onToggled: root.draftRememberKey = checked
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                visible: root.draftProvider === "custom" || root.draftExtraHeaders.trim().length > 0
                                spacing: 0

                                SettingRow {
                                    title: qsTr("Custom HTTP Headers (Optional)")
                                    description: qsTr("One 'Key: Value' per line or JSON object (saved only in 0600 config when remembered)")
                                    keywords: "headers http custom auth token referer gateway"
                                    filterText: root.searchFilter

                                    Rectangle {
                                        Layout.preferredWidth: 280
                                        implicitHeight: 68
                                        radius: Theme.radiusMd + 2
                                        color: Theme.bgElevated
                                        border.color: headersArea.activeFocus ? Theme.accent : Theme.border
                                        border.width: 1

                                        ScrollView {
                                            anchors.fill: parent
                                            anchors.margins: Theme.s2
                                            clip: true

                                            TextArea {
                                                id: headersArea
                                                width: parent.width
                                                font.family: Theme.fontMono
                                                font.pixelSize: Theme.textSm
                                                color: Theme.textPrimary
                                                placeholderTextColor: Theme.textMuted
                                                placeholderText: "X-Custom-Auth: ...\nHTTP-Referer: https://..."
                                                selectByMouse: true
                                                wrapMode: TextEdit.Wrap
                                                background: Item {}
                                                padding: 0
                                                text: root.draftExtraHeaders
                                                onTextChanged: {
                                                    if (text !== root.draftExtraHeaders) {
                                                        root.draftExtraHeaders = text
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            SettingRow {
                                title: qsTr("Reasoning Effort")
                                description: qsTr("Adjust model thinking depth across OpenAI, Anthropic, Gemini, and reasoning gateways (Auto keeps upstream default)")
                                keywords: "reasoning thinking effort depth budget cot"
                                filterText: root.searchFilter

                                SegmentedControl {
                                    compact: true
                                    Layout.preferredWidth: 320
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

                            ColumnLayout {
                                Layout.fillWidth: true
                                visible: (root.draftApiFormat === "anthropic" || root.draftApiFormat === "gemini") && root.draftReasoningEffort !== "off"
                                spacing: 0

                                SettingRow {
                                    title: qsTr("Thinking Token Budget")
                                    description: qsTr("Optional explicit token budget for Anthropic / Gemini (0 uses effort preset)")
                                    keywords: "thinking budget tokens anthropic gemini"
                                    filterText: root.searchFilter

                                    AppTextField {
                                        Layout.preferredWidth: 160
                                        monospace: true
                                        placeholderText: qsTr("0 = effort preset")
                                        text: root.draftThinkingBudget
                                        onTextEdited: root.draftThinkingBudget = text
                                    }
                                }
                            }

                            Rectangle {
                                objectName: "settingsConnTestBanner"
                                visible: !!(Settings.connectionTestResult && Settings.connectionTestResult.length > 0)
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                implicitHeight: visible ? connResRow.implicitHeight + Theme.s2 * 2 : 0
                                radius: Theme.radiusMd + 2
                                clip: true
                                color: (Settings.connectionTestOk === true) ? Theme.successSubtle : Theme.dangerSubtle
                                border.color: Theme.alpha((Settings.connectionTestOk === true) ? Theme.success : Theme.danger, 0.35)
                                border.width: 1

                                RowLayout {
                                    id: connResRow
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: Theme.s3
                                    anchors.rightMargin: Theme.s2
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
                                        maximumLineCount: 6
                                        elide: Text.ElideRight
                                    }

                                    IconButton {
                                        visible: Settings.connectionTestOk !== true
                                        buttonSize: 22
                                        iconSize: 12
                                        iconName: Icons.copy
                                        tooltipText: qsTr("Copy")
                                        onClicked: Utils.copyToClipboard(Settings.connectionTestResult || "")
                                    }
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                AppButton {
                                    variant: "secondary"
                                    iconName: Icons.zap
                                    loading: !!Settings.testingConnection
                                    text: qsTr("Test Connection")
                                    onClicked: {
                                        if (root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
                                            root.openToast(qsTr("Please enter an http(s):// Base URL for Custom API"), "danger")
                                            return
                                        }
                                        Workbench.testModelConnection(root.draftProvider, root.draftModel, root.draftBaseUrl, root.draftApiKey, root.draftApiFormat, root.draftExtraHeaders)
                                    }
                                }

                                Item { Layout.fillWidth: true }

                                GradientButton {
                                    iconName: Icons.check
                                    text: qsTr("Apply Model Settings")
                                    onClicked: {
                                        if (root.draftProvider === "custom" && root.draftBaseUrl.trim().length === 0) {
                                            root.openToast(qsTr("Please enter an http(s):// Base URL for Custom API"), "danger")
                                            return
                                        }
                                        var parsedBudget = Math.max(0, parseInt(root.draftThinkingBudget, 10) || 0)
                                        Workbench.applyModelConfig(root.draftProvider, root.draftModel, root.draftBaseUrl, root.draftApiKey, root.draftRememberKey, root.draftApiFormat, root.draftExtraHeaders, root.draftReasoningEffort, parsedBudget)
                                    }
                                }
                            }
                        }

                        // 4B. WORKSPACE ACCOUNT
                        Card {
                            visible: root.sectionVisible("account")
                            Layout.fillWidth: true
                            iconName: Icons.user
                            title: qsTr("Workspace Account")
                            subtitle: qsTr("Manage team or cloud gateway sign-in and synchronized AI credentials")

                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: accStatusRow.implicitHeight + Theme.s3 * 2
                                radius: Theme.radiusLg
                                color: Theme.bgElevated
                                border.color: Theme.borderSubtle
                                border.width: 1

                                RowLayout {
                                    id: accStatusRow
                                    anchors.fill: parent
                                    anchors.margins: Theme.s3
                                    spacing: Theme.s3

                                    AgentOrb {
                                        size: 40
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
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                text: Settings.accountSignedIn
                                                    ? Settings.accountEmail
                                                    : qsTr("Not signed in")
                                                font.family: Theme.fontSans
                                                font.pixelSize: Theme.textBase
                                                font.weight: Theme.weightSemiBold
                                                color: Theme.textPrimary
                                                elide: Text.ElideRight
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
                                            Layout.minimumWidth: 0
                                            text: Settings.accountSignedIn
                                                ? qsTr("Authenticated via account gateway; access credential is protected with 0600 local permissions.")
                                                : qsTr("Sign in with your workspace account to auto-configure gateway URL and AI access.")
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textSm
                                            color: Theme.textSecondary
                                            wrapMode: Text.Wrap
                                        }
                                    }
                                }
                            }

                            KeyValueRow {
                                visible: Settings.accountSignedIn
                                label: qsTr("Account Email")
                                value: Settings.accountEmail || "—"
                            }

                            KeyValueRow {
                                visible: Settings.accountSignedIn
                                label: qsTr("Gateway URL")
                                value: Settings.accountGatewayUrl || "—"
                                monospace: true
                            }

                            KeyValueRow {
                                label: qsTr("AI Connection State")
                                value: Workbench.llmConfigured
                                    ? ((Workbench.provider || Settings.provider) + " · " + (Workbench.model || Settings.model || "default"))
                                    : qsTr("Standby (Not connected)")
                                monospace: true
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                GradientButton {
                                    iconName: Icons.user
                                    text: Settings.accountSignedIn ? qsTr("Switch Account") : qsTr("Sign In with Account")
                                    onClicked: root.openAiConnectRequested("account")
                                }

                                AppButton {
                                    variant: "secondary"
                                    iconName: Icons.plugZap
                                    text: qsTr("Configure API Key")
                                    onClicked: root.activeSection = "model"
                                }

                                AppButton {
                                    variant: "secondary"
                                    iconName: Icons.keyRound
                                    text: qsTr("Manage License")
                                    onClicked: root.openLicenseRequested()
                                }

                                AppButton {
                                    visible: Settings.accountSignedIn
                                    variant: "danger"
                                    text: qsTr("Sign Out")
                                    onClicked: {
                                        Workbench.signOutAccount()
                                        root.openToast(qsTr("Signed out from account"), "info")
                                    }
                                }
                            }
                        }

                        // 5. HARDWARE
                        Card {
                            visible: root.sectionVisible("hardware")
                            Layout.fillWidth: true
                            iconName: Icons.hardware
                            title: qsTr("Hardware Defaults")

                            SettingRow {
                                title: qsTr("Default Probe Backend")
                                description: qsTr("Preferred hardware debug probe driver when connecting")
                                keywords: "probe jlink openocd mock"
                                filterText: root.searchFilter

                                AppComboBox {
                                    model: ["jlink", "openocd", "mock"]
                                    currentIndex: Math.max(0, ["jlink", "openocd", "mock"].indexOf(Settings.probeBackend || "jlink"))
                                    onActivated: Settings.probeBackend = currentText
                                }
                            }

                            SettingRow {
                                title: qsTr("Default UART Baudrate")
                                description: qsTr("Serial baudrate used when starting UART capture")
                                keywords: "uart serial baudrate port"
                                filterText: root.searchFilter

                                AppComboBox {
                                    model: ["9600", "38400", "115200", "230400", "460800", "921600"]
                                    currentIndex: Math.max(0, ["9600", "38400", "115200", "230400", "460800", "921600"].indexOf(String(Settings.uartBaudrate || 115200)))
                                    onActivated: Settings.uartBaudrate = parseInt(currentText, 10)
                                }
                            }
                        }

                        // 6. SAFETY INTERLOCK
                        Card {
                            visible: root.sectionVisible("safety")
                            Layout.fillWidth: true
                            iconName: Icons.shield
                            title: qsTr("Hardware Safety Interlock")
                            subtitle: qsTr("Host-enforced HITL approval gates that cannot be bypassed by the LLM")

                            GridLayout {
                                Layout.fillWidth: true
                                columns: 3
                                columnSpacing: Theme.s3

                                Repeater {
                                    model: [
                                        { id: "interactive", icon: Icons.shieldAlert, color: Theme.warning, title: qsTr("Interactive"), desc: qsTr("Prompt before workspace writes, shell commands, probe changes, and dangerous hardware writes.") },
                                        { id: "auto_safe",   icon: Icons.shieldCheck, color: Theme.success, title: qsTr("Auto-Safe"),   desc: qsTr("Auto-allow safe reads and builds; still requires HITL approval for hardware_danger operations.") },
                                        { id: "read_only",   icon: Icons.lock,        color: Theme.info,    title: qsTr("Read-Only"),   desc: qsTr("Allow inspection only (SVD, RAM watch, logs). Blocks all writes, flashes, and resets.") }
                                    ]

                                    delegate: Rectangle {
                                        id: modeCard
                                        required property var modelData
                                        readonly property bool selected: (Workbench.interlockMode || "interactive") === modelData.id

                                        Layout.fillWidth: true
                                        Layout.preferredWidth: 1
                                        implicitHeight: modeCol.implicitHeight + Theme.s3 * 2
                                        radius: Theme.radiusMd + 2
                                        color: selected ? Theme.alpha(modelData.color, Theme.isDark ? 0.14 : 0.10) : Theme.bgElevated
                                        border.color: selected ? modelData.color : Theme.borderSubtle
                                        border.width: selected ? 2 : 1

                                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                                        TapHandler { onTapped: Workbench.setInterlockMode(modeCard.modelData.id) }

                                        ColumnLayout {
                                            id: modeCol
                                            anchors.fill: parent
                                            anchors.margins: Theme.s3
                                            spacing: Theme.s2

                                            RowLayout {
                                                spacing: Theme.s2
                                                Icon { name: modeCard.modelData.icon; size: 15; color: modeCard.modelData.color }
                                                Text {
                                                    text: modeCard.modelData.title
                                                    font.family: Theme.fontSans
                                                    font.pixelSize: Theme.textBase
                                                    font.weight: Theme.weightSemiBold
                                                    color: Theme.textPrimary
                                                }
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                text: modeCard.modelData.desc
                                                font.family: Theme.fontSans
                                                font.pixelSize: Theme.textXs
                                                color: Theme.textSecondary
                                                wrapMode: Text.Wrap
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // 7. UPDATES
                        Card {
                            visible: root.sectionVisible("updates")
                            Layout.fillWidth: true
                            iconName: Icons.download
                            title: qsTr("Software Updates")

                            SettingRow {
                                title: qsTr("Check for Updates Automatically")
                                description: qsTr("Verify signed releases over HTTPS at startup")
                                keywords: "update release version check"
                                filterText: root.searchFilter

                                AppSwitch {
                                    checked: Settings.autoCheckUpdates !== undefined ? Settings.autoCheckUpdates : true
                                    onToggled: Settings.autoCheckUpdates = checked
                                }
                            }

                            SettingRow {
                                title: qsTr("Current Version: %1").arg(AppInfo.version || "0.1.0")
                                description: Updater.updateAvailable ? qsTr("Update %1 is available").arg(Updater.latestVersion) : qsTr("You are on the latest release")
                                keywords: "update download install version"
                                filterText: root.searchFilter

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    iconName: Icons.refresh
                                    text: qsTr("Check for Updates")
                                    onClicked: {
                                        Updater.checkForUpdates()
                                        root.openUpdateRequested()
                                    }
                                }
                            }
                        }

                        // 8. PRIVACY & DIAGNOSTICS
                        Card {
                            visible: root.sectionVisible("privacy")
                            Layout.fillWidth: true
                            iconName: Icons.fileDown
                            title: qsTr("Privacy & Diagnostics")

                            SettingRow {
                                title: qsTr("Anonymous Crash & Usage Telemetry")
                                description: qsTr("Off by default. API keys, source code, and firmware binaries are never collected.")
                                keywords: "privacy telemetry crash opt-in"
                                filterText: root.searchFilter

                                AppSwitch {
                                    checked: Settings.telemetryOptIn === true
                                    onToggled: Settings.telemetryOptIn = checked
                                }
                            }

                            SettingRow {
                                title: qsTr("Export Diagnostics Bundle")
                                description: qsTr("Package sanitized logs, environment info, and crash dumps into a .zip archive")
                                keywords: "diagnostics export zip logs support"
                                filterText: root.searchFilter

                                AppButton {
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    iconName: Icons.fileDown
                                    text: qsTr("Export ZIP...")
                                    onClicked: diagExportDlg.open()
                                }
                            }
                        }

                        // 9. LICENSE
                        Card {
                            visible: root.sectionVisible("license")
                            Layout.fillWidth: true
                            iconName: Icons.keyRound
                            title: qsTr("License")

                            SettingRow {
                                title: qsTr("License Status")
                                description: License.status === "active"
                                    ? qsTr("Licensed to %1 (%2)").arg(License.licensedTo || "User").arg(License.tier || "Pro")
                                    : qsTr("Trial: %1 days remaining").arg(License.trialDaysRemaining || 0)
                                keywords: "license activation key trial machine id"
                                filterText: root.searchFilter

                                GradientButton {
                                    buttonSize: "sm"
                                    iconName: Icons.keyRound
                                    text: qsTr("Manage License")
                                    onClicked: root.openLicenseRequested()
                                }
                            }
                        }

                        // 10. ABOUT
                        Card {
                            visible: root.sectionVisible("about")
                            Layout.fillWidth: true
                            iconName: Icons.info
                            title: qsTr("About MCU Harness Studio")

                            KeyValueRow { label: qsTr("Studio Version"); value: AppInfo.version || "0.1.0"; monospace: true }
                            KeyValueRow { label: qsTr("Engine Version"); value: AppInfo.engineVersion || "0.1.0"; monospace: true }
                            KeyValueRow { label: qsTr("Git Commit");     value: AppInfo.gitHash || "dev"; monospace: true; copyable: true }

                            RowLayout {
                                Layout.fillWidth: true
                                Item { Layout.fillWidth: true }
                                AppButton {
                                    buttonSize: "sm"
                                    variant: "secondary"
                                    text: qsTr("View Third-Party Licenses & Credits")
                                    onClicked: root.openAboutRequested()
                                }
                            }
                        }

                        Item { Layout.preferredHeight: Theme.s6 }
                    }
                }
            }
        }
    }
}
