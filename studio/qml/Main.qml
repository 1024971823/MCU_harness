pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtQuick.Layouts
import McuStudio
import "components"
import "shell"
import "pages"
import "plugins"
import "dialogs"

ApplicationWindow {
    id: win
    visible: true
    width: 1440
    height: 900
    minimumWidth: 1100
    minimumHeight: 700
    color: Theme.bgCanvas

    readonly property var targetObj: Workbench.target || ({})
    readonly property string projectBasename: targetObj.projectDir ? Utils.basename(targetObj.projectDir) : ""
    title: qsTr("MCU Harness Studio") + (projectBasename.length > 0 ? " — " + projectBasename : "")

    property int activePage: 0
    property bool threadsVisible: true
    property bool pluginPanelVisible: false
    property string activePlugin: "probe"
    property bool pluginMaximized: false
    property int _preMaximizePage: 0

    // Expose dialog/page references for ScreenshotDriver & Shortcuts
    readonly property alias approvalDialog: approvalDlg
    readonly property alias commandPalette: cmdPalette
    readonly property alias onboardingWizard: onboardingDlg
    readonly property alias licenseDialog: licenseDlg
    readonly property alias updateDialog: updateDlg
    readonly property alias crashReportDialog: crashDlg
    readonly property alias aboutDialog: aboutDlg
    readonly property alias aiConnectDialog: aiConnectDlg
    readonly property alias settingsPage: settingsPg
    readonly property alias chatPage: chatPg

    onThreadsVisibleChanged: {
        if (Settings.threadsPanelVisible !== threadsVisible) {
            Settings.setThreadsPanelVisible(threadsVisible)
        }
    }

    onPluginPanelVisibleChanged: {
        if (Settings.pluginPanelVisible !== pluginPanelVisible) {
            Settings.setPluginPanelVisible(pluginPanelVisible)
        }
    }

    onActivePluginChanged: {
        if (Settings.activePlugin !== activePlugin) {
            Settings.setActivePlugin(activePlugin)
        }
    }

    onActivePageChanged: {
        if (Theme.animationsEnabled) {
            pageEnterAnim.restart()
        }
    }

    function showToast(msg, level, actionText, cb) {
        toastHost.show(msg, level || "info", actionText || "", cb)
    }

    function openPage(idx) {
        if (idx !== 5) {
            pluginMaximized = false
        }
        activePage = idx
    }

    function firstEnabledPluginId() {
        var plugs = PluginRegistry.plugins
        for (var i = 0; i < plugs.length; ++i) {
            if (PluginRegistry.isEnabled(plugs[i].id)) return plugs[i].id
        }
        return "probe"
    }

    function openPlugin(id) {
        var targetId = (id && PluginRegistry.byId(id)) ? id : firstEnabledPluginId()
        activePlugin = targetId
        Settings.setActivePlugin(targetId)
        if (pluginMaximized) {
            pluginMaximized = false
            activePage = (_preMaximizePage >= 0 && _preMaximizePage <= 4) ? _preMaximizePage : 0
        }
        pluginPanelVisible = true
        Settings.setPluginPanelVisible(true)
    }

    function togglePluginPanel() {
        if (pluginMaximized) {
            restorePlugin()
            pluginPanelVisible = false
            return
        }
        if (!pluginPanelVisible) {
            if (!activePlugin || !PluginRegistry.byId(activePlugin)) {
                activePlugin = firstEnabledPluginId()
            }
            pluginPanelVisible = true
        } else {
            pluginPanelVisible = false
        }
    }

    function maximizePlugin() {
        if (activePage !== 5) {
            _preMaximizePage = activePage
        }
        if (!activePlugin || !PluginRegistry.byId(activePlugin)) {
            activePlugin = firstEnabledPluginId()
        }
        pluginMaximized = true
        activePage = 5
    }

    function restorePlugin() {
        pluginMaximized = false
        activePage = (_preMaximizePage >= 0 && _preMaximizePage <= 4) ? _preMaximizePage : 0
    }

    Component.onCompleted: {
        if (!AppInfo.screenshotMode) {
            if (Settings.threadsPanelVisible !== undefined) threadsVisible = Settings.threadsPanelVisible
            if (Settings.pluginPanelVisible !== undefined) pluginPanelVisible = Settings.pluginPanelVisible
            if (Settings.activePlugin && Settings.activePlugin.length > 0) activePlugin = Settings.activePlugin
            if (Settings.firstRunCompleted === false) {
                onboardingDlg.open()
            } else if (Diagnostics.hasCrashReport) {
                crashDlg.open()
            }
        }
    }

    Connections {
        target: Workbench
        function onPendingApprovalsCountChanged() {
            if (!AppInfo.screenshotMode && (Workbench.pendingApprovalsCount || 0) > 0 && !approvalDlg.opened) {
                approvalDlg.demoOverride = null
                approvalDlg.open()
            }
        }
        function onAiSetupRequired(reason) {
            if (!AppInfo.screenshotMode && !aiConnectDlg.opened) {
                aiConnectDlg.openWithTab("api", reason || "")
            }
        }
        function onBuildFinished(ok, summary) {
            win.showToast(summary, ok ? "success" : "error")
        }
        function onWorkspaceChangeReverted(path, ok, message) {
            win.showToast(message, ok ? "success" : "error")
        }
        function onConversationCompacted(compacted, previousCount, messageCount) {
            if (compacted) {
                win.showToast(qsTr("Context compacted: %1 -> %2 messages").arg(previousCount).arg(messageCount), "info")
            }
        }
        function onTraceActionFinished(action, ok, message) {
            if (message && message.length > 0) win.showToast(message, ok ? "success" : "error")
        }
        function onLogicActionFinished(ok, message) {
            if (message && message.length > 0) win.showToast(message, ok ? "success" : "error")
        }
        function onHilActionFinished(ok, message) {
            if (message && message.length > 0) win.showToast(message, ok ? "success" : "error")
        }
    }

    // Global Application Shortcuts
    Shortcut {
        sequences: ["Ctrl+K", "Ctrl+Shift+P"]
        context: Qt.ApplicationShortcut
        onActivated: cmdPalette.openPalette()
    }
    Shortcut {
        sequence: "Ctrl+B"
        context: Qt.ApplicationShortcut
        onActivated: win.threadsVisible = !win.threadsVisible
    }
    Shortcut {
        sequence: "Ctrl+J"
        context: Qt.ApplicationShortcut
        onActivated: win.togglePluginPanel()
    }
    Shortcut {
        sequence: "Ctrl+,"
        context: Qt.ApplicationShortcut
        onActivated: win.openPage(4)
    }
    Shortcut {
        sequence: "Ctrl+1"
        context: Qt.ApplicationShortcut
        onActivated: win.openPage(0)
    }
    Shortcut {
        sequence: "Ctrl+2"
        context: Qt.ApplicationShortcut
        onActivated: win.openPage(1)
    }
    Shortcut {
        sequence: "Ctrl+3"
        context: Qt.ApplicationShortcut
        onActivated: win.openPage(2)
    }
    Shortcut {
        sequence: "Ctrl+4"
        context: Qt.ApplicationShortcut
        onActivated: win.openPage(3)
    }
    Shortcut {
        sequence: "Ctrl+L"
        context: Qt.ApplicationShortcut
        onActivated: {
            win.openPage(0)
            chatPg.focusComposer()
        }
    }
    Shortcut {
        sequence: "Ctrl+N"
        context: Qt.ApplicationShortcut
        onActivated: {
            Workbench.newSession()
            win.openPage(0)
            win.showToast(qsTr("Started a new chat"), "info")
        }
    }
    Shortcut {
        sequence: "Ctrl+O"
        context: Qt.ApplicationShortcut
        onActivated: projectFolderDlg.open()
    }
    Shortcut {
        sequence: "F5"
        context: Qt.ApplicationShortcut
        onActivated: {
            Workbench.refreshSnapshot()
            win.showToast(qsTr("Telemetry refreshed"), "info")
        }
    }
    Shortcut {
        sequence: "Escape"
        context: Qt.ApplicationShortcut
        onActivated: {
            if (bootOverlay.active) bootOverlay.skip()
            else if (cmdPalette.opened) cmdPalette.close()
            else if (aiConnectDlg.opened) aiConnectDlg.close()
            else if (aboutDlg.opened) aboutDlg.close()
            else if (licenseDlg.opened) licenseDlg.close()
            else if (updateDlg.opened) updateDlg.close()
            else if (win.pluginMaximized) win.restorePlugin()
            else if (Workbench.turnRunning) Workbench.abortTurn()
        }
    }

    FolderDialog {
        id: projectFolderDlg
        title: qsTr("Open Embedded Project Directory")
        onAccepted: {
            Workbench.openProject(selectedFolder)
            win.showToast(qsTr("Opened project: %1").arg(Utils.basename(selectedFolder)), "success")
        }
    }

    // Internal components for full-screen maximized plugin page (StackLayout index 5)
    Component { id: maxProbeComp; ProbePlugin {} }
    Component { id: maxBuildComp; BuildPlugin {} }
    Component { id: maxPeriphComp; PeripheralsPlugin {} }
    Component { id: maxWatchComp; WatchPlugin {} }
    Component { id: maxRtosComp; RtosPlugin {} }
    Component { id: maxConsoleComp; ConsolePlugin {} }
    Component { id: maxAuditComp; AuditPlugin {} }
    Component { id: maxEngineComp; EngineLogPlugin {} }
    Component { id: maxTraceComp; TracePlugin {} }
    Component { id: maxLogicComp; LogicPlugin {} }
    Component { id: maxHilComp; HilPlugin {} }

    function maxComponentForPlugin(id) {
        switch (id) {
        case "probe":       return maxProbeComp
        case "build":       return maxBuildComp
        case "peripherals": return maxPeriphComp
        case "watch":       return maxWatchComp
        case "rtos":    return maxRtosComp
        case "console": return maxConsoleComp
        case "audit":   return maxAuditComp
        case "engine":  return maxEngineComp
        case "trace":   return maxTraceComp
        case "logic":   return maxLogicComp
        case "hil":     return maxHilComp
        default:        return maxProbeComp
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Codex Desktop 3-Zone Workspace: Unified Sidebar + Main Canvas + Inspector Drawer
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Zone 1: Unified Codex × Rhine Lab Sidebar
            ThreadsPanel {
                Layout.fillHeight: true
                sidebarOpen: win.threadsVisible
                activePage: win.activePage
                pendingApprovalsCount: Workbench.pendingApprovalsCount || 0
                onPageSelected: function(idx) { win.openPage(idx) }
                onCollapseRequested: win.threadsVisible = false
                onNewChatRequested: {
                    Workbench.newSession()
                    win.openPage(0)
                    win.showToast(qsTr("Started a new chat"), "info")
                }
                onLoadSessionRequested: function(sid) {
                    Workbench.loadSession(sid)
                    win.openPage(0)
                }
                onOpenProbeRequested: win.openPlugin("probe")
                onOpenSettingsRequested: win.openPage(4)
                onOpenLicenseRequested: licenseDlg.open()
                onOpenProjectRequested: projectFolderDlg.open()
                onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
            }

            // Zone 2 + Zone 3 Container
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                TopBar {
                    Layout.fillWidth: true
                    activePage: win.activePage
                    threadsVisible: win.threadsVisible
                    pluginPanelVisible: win.pluginPanelVisible && !win.pluginMaximized
                    chatViewMode: chatPg.viewMode
                    taskCount: chatPg.taskCount
                    hazardCount: chatPg.hazardCount
                    onOpenProjectRequested: projectFolderDlg.open()
                    onToggleThreadsRequested: win.threadsVisible = !win.threadsVisible
                    onTogglePluginPanelRequested: win.togglePluginPanel()
                    onOpenCommandPaletteRequested: cmdPalette.openPalette()
                    onOpenAiConnectRequested: function(tab) { aiConnectDlg.openWithTab(tab, "") }
                    onChatViewModeSelected: function(mode) { chatPg.viewMode = mode }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 0

                    // Main Page Stack with smooth Rhine slide/fade transition
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true

                        ParallelAnimation {
                            id: pageEnterAnim
                            NumberAnimation {
                                target: pageStack
                                property: "opacity"
                                from: 0.72; to: 1.0
                                duration: 180; easing.type: Theme.easingType
                            }
                            NumberAnimation {
                                target: pageTranslate
                                property: "y"
                                from: 8; to: 0
                                duration: 180; easing.type: Theme.easingType
                            }
                        }

                        StackLayout {
                            id: pageStack
                            anchors.fill: parent
                            currentIndex: win.activePage
                            transform: Translate { id: pageTranslate; y: 0 }

                            // 0: Chat
                            ChatPage {
                                id: chatPg
                                onOpenSettingsRequested: function(section) {
                                    win.openPage(4)
                                    if (section) settingsPg.activeSection = section
                                }
                                onOpenApprovalRequested: {
                                    approvalDlg.demoOverride = null
                                    approvalDlg.open()
                                }
                                onOpenPluginRequested: function(pluginId) {
                                    win.openPlugin(pluginId)
                                }
                                onOpenAiConnectRequested: function(tab, reason) {
                                    aiConnectDlg.openWithTab(tab, reason)
                                }
                            }

                            // 1: Skills
                            SkillsPage {
                                onRunSkillRequested: function(cmd) {
                                    win.openPage(0)
                                    chatPg.insertSkill(cmd)
                                    chatPg.focusComposer()
                                }
                                onOpenAiConnectRequested: function(tab) {
                                    aiConnectDlg.openWithTab(tab, "")
                                }
                            }

                            // 2: Plugins
                            PluginsPage {
                                onOpenPluginRequested: function(pluginId) {
                                    win.openPlugin(pluginId)
                                }
                            }

                            // 3: History
                            HistoryPage {
                                onSessionOpened: win.openPage(0)
                                onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
                            }

                            // 4: Settings
                            SettingsPage {
                                id: settingsPg
                                onOpenLicenseRequested: licenseDlg.open()
                                onOpenUpdateRequested: updateDlg.open()
                                onOpenAboutRequested: aboutDlg.open()
                                onOpenAiConnectRequested: function(tab) {
                                    aiConnectDlg.openWithTab(tab, "")
                                }
                                onOpenToast: function(msg, lvl) { win.showToast(msg, lvl) }
                            }

                            // 5: Maximized Plugin View
                            Item {
                                id: maximizedPluginPage
                                readonly property var maxMeta: PluginRegistry.byId(win.activePlugin) || PluginRegistry.plugins[0]

                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 0

                                    PanelHeader {
                                        Layout.fillWidth: true
                                        icon: maximizedPluginPage.maxMeta ? maximizedPluginPage.maxMeta.icon : Icons.cpu
                                        hue: maximizedPluginPage.maxMeta ? maximizedPluginPage.maxMeta.hue : Theme.hueAmber
                                        title: maximizedPluginPage.maxMeta ? maximizedPluginPage.maxMeta.name : qsTr("Plugin")
                                        maximizable: true
                                        maximized: true
                                        closable: true
                                        onMaximizeRequested: win.restorePlugin()
                                        onCloseRequested: {
                                            win.restorePlugin()
                                            win.pluginPanelVisible = false
                                        }
                                    }

                                    Loader {
                                        id: maxPluginLoader
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        active: win.activePage === 5 && win.pluginMaximized && win.activePlugin.length > 0
                                        sourceComponent: win.maxComponentForPlugin(win.activePlugin)
                                    }
                                }

                                Connections {
                                    target: maxPluginLoader.item
                                    ignoreUnknownSignals: true
                                    function onToastRequested(msg, level) {
                                        win.showToast(msg, level)
                                    }
                                    function onAskAgentRequested(prompt) {
                                        win.openPage(0)
                                        chatPg.viewMode = "chat"
                                        Workbench.sendMessage(prompt)
                                    }
                                    function onOpenPluginRequested(pluginId) {
                                        win.openPlugin(pluginId)
                                    }
                                }
                            }
                        }
                    }

                    // Zone 3: Slide-over Hardware & Telemetry Inspector Drawer
                    PluginPanel {
                        Layout.fillHeight: true
                        activePlugin: win.activePlugin
                        panelOpen: win.pluginPanelVisible && !win.pluginMaximized && win.activePage !== 5
                        onPluginSelected: function(pluginId) { win.openPlugin(pluginId) }
                        onMaximizeRequested: win.maximizePlugin()
                        onCloseRequested: win.pluginPanelVisible = false
                        onToastRequested: function(msg, level) { win.showToast(msg, level) }
                        onAskAgentRequested: function(prompt) {
                            win.openPage(0)
                            chatPg.viewMode = "chat"
                            Workbench.sendMessage(prompt)
                        }
                        onOpenPluginRequested: function(pluginId) {
                            win.openPlugin(pluginId)
                        }
                    }
                }
            }
        }

        StatusBar {
            Layout.fillWidth: true
            onOpenPluginRequested: function(pluginId) { win.openPlugin(pluginId) }
            onOpenSettingsSection: function(section) {
                win.openPage(4)
                if (section) settingsPg.activeSection = section
            }
            onOpenApprovalDialog: {
                approvalDlg.demoOverride = null
                approvalDlg.open()
            }
            onOpenLicenseDialog: licenseDlg.open()
            onOpenUpdateDialog: updateDlg.open()
            onOpenAiConnectRequested: function(tab) {
                aiConnectDlg.openWithTab(tab, "")
            }
        }
    }

    ToastHost {
        id: toastHost
        anchors.fill: parent
        anchors.bottomMargin: Theme.statusBarHeight
    }

    // Dialogs & Overlays
    ApprovalDialog {
        id: approvalDlg
        onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
    }

    CommandPalette {
        id: cmdPalette
        onExecuteAction: function(actionId, payload) {
            if (actionId === "nav") win.openPage(payload)
            else if (actionId === "openPlugin") win.openPlugin(payload)
            else if (actionId === "toggleThreads") win.threadsVisible = !win.threadsVisible
            else if (actionId === "togglePluginPanel") win.togglePluginPanel()
            else if (actionId === "newSession") { Workbench.newSession(); win.openPage(0) }
            else if (actionId === "openProject") projectFolderDlg.open()
            else if (actionId === "refresh") Workbench.refreshSnapshot()
            else if (actionId === "theme") Settings.setTheme(Theme.isDark ? "light" : "dark")
            else if (actionId === "replayBoot") bootOverlay.replay()
            else if (actionId === "language") Settings.setLanguage(Settings.language === "zh_CN" ? "en" : "zh_CN")
            else if (actionId === "license") licenseDlg.open()
            else if (actionId === "updates") updateDlg.open()
            else if (actionId === "about") aboutDlg.open()
            else if (actionId === "playbook") {
                win.openPage(0)
                chatPg.insertSkill(payload + " ")
                chatPg.focusComposer()
            }
            else if (actionId === "probeConnect") Workbench.probeConnect(Settings.probeBackend || "jlink")
            else if (actionId === "discoverProbes") {
                win.openPlugin("probe")
                Workbench.discoverProbes()
            }
            else if (actionId === "probeDisconnect") Workbench.probeDisconnect()
            else if (actionId === "probeHalt") Workbench.probeHalt()
            else if (actionId === "probeResume") Workbench.probeResume()
            else if (actionId === "buildFirmware") {
                win.openPlugin("build")
                Workbench.runBuild(false, false)
            }
            else if (actionId === "buildAndFlash") {
                win.openPlugin("build")
                Workbench.runBuild(false, true)
            }
            else if (actionId === "refreshFootprint") {
                win.openPlugin("build")
                Workbench.refreshFootprint()
            }
            else if (actionId === "diagnoseCrash") {
                win.openPlugin("peripherals")
                Workbench.runCrashDiagnosis(false)
            }
            else if (actionId === "compactContext") {
                Workbench.compactConversation()
            }
            else if (actionId === "cycleReasoning") {
                var levels = ["auto", "low", "medium", "high", "off"]
                var cur = Workbench.reasoningEffort || "auto"
                var idx = levels.indexOf(cur)
                Workbench.setReasoningEffort(levels[(idx + 1) % levels.length])
            }
            else if (actionId === "reviewChanges") {
                win.openPage(0)
                if (chatPg.changesDrawer) chatPg.changesDrawer.open()
            }
            else if (actionId === "probeFlash") {
                var fw = (Workbench.target && Workbench.target.elfPath) ? Workbench.target.elfPath : ""
                if (fw.length === 0) {
                    win.openPlugin("probe")
                    win.showToast(qsTr("Select a firmware image in Probe & Target to flash"), "info")
                } else {
                    Workbench.probeFlash(
                        fw,
                        "",
                        true,
                        true,
                        true,
                        Settings.probeBackend || "jlink",
                        (Workbench.target && Workbench.target.device) ? Workbench.target.device : ""
                    )
                    win.showToast(qsTr("Flashing %1…").arg(Utils.basename(fw)), "info")
                }
            }
        }
    }

    OnboardingWizard {
        id: onboardingDlg
        onCompleted: win.showToast(qsTr("Workspace ready!"), "success")
    }

    LicenseDialog {
        id: licenseDlg
        onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
    }

    UpdateDialog {
        id: updateDlg
        onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
    }

    CrashReportDialog {
        id: crashDlg
        onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
    }

    AboutDialog {
        id: aboutDlg
        onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
    }

    AiConnectDialog {
        id: aiConnectDlg
        onToastRequested: function(msg, lvl) { win.showToast(msg, lvl) }
        onOpenLicenseRequested: licenseDlg.open()
        onOpenSettingsRequested: function(section) {
            win.openPage(4)
            if (section) settingsPg.activeSection = section
        }
    }

    // Rhine Lab Entrance / Terminal Boot Animation Overlay (auto-disabled in screenshotMode)
    RhineBootOverlay {
        id: bootOverlay
        anchors.fill: parent
    }

    Loader {
        id: screenshotDriverLoader
        objectName: "screenshotDriver"
        active: AppInfo.screenshotMode
        source: "shell/ScreenshotDriver.qml"
        onLoaded: {
            if (item) item.mainWindow = win
        }

        function gotoState(state) {
            var drv = item as ScreenshotDriver
            if (drv) {
                drv.gotoState(state)
            }
        }
    }
}
