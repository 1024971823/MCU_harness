pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"
import "../plugins"

Rectangle {
    id: root
    property string activePlugin: "probe"
    property bool panelOpen: false

    signal pluginSelected(string pluginId)
    signal maximizeRequested()
    signal closeRequested()
    signal toastRequested(string msg, string level)
    signal askAgentRequested(string prompt)
    signal openPluginRequested(string pluginId)

    function clampWidth(w) {
        return Math.max(360, Math.min(720, Math.round(w)))
    }

    property int targetWidth: clampWidth(Settings.pluginPanelWidth || Theme.pluginPanelDefaultWidth)
    readonly property int desiredWidth: panelOpen ? targetWidth : 0
    property int animatedWidth: desiredWidth

    Behavior on animatedWidth {
        enabled: Theme.animationsEnabled && !resizeHandle.active
        NumberAnimation {
            duration: 200
            easing.type: Theme.easingType
        }
    }

    Connections {
        target: Settings
        function onPluginPanelWidthChanged() {
            if (!resizeHandle.active) {
                root.targetWidth = root.clampWidth(Settings.pluginPanelWidth || Theme.pluginPanelDefaultWidth)
            }
        }
    }

    Layout.preferredWidth: animatedWidth
    visible: animatedWidth > 0
    clip: true
    color: Theme.bgPanel

    readonly property var pluginMeta: PluginRegistry.byId(activePlugin) || PluginRegistry.plugins[0]

    Component { id: probeComp; ProbePlugin {} }
    Component { id: buildComp; BuildPlugin {} }
    Component { id: periphComp; PeripheralsPlugin {} }
    Component { id: watchComp; WatchPlugin {} }
    Component { id: rtosComp; RtosPlugin {} }
    Component { id: consoleComp; ConsolePlugin {} }
    Component { id: auditComp; AuditPlugin {} }
    Component { id: engineComp; EngineLogPlugin {} }
    Component { id: traceComp; TracePlugin {} }
    Component { id: logicComp; LogicPlugin {} }
    Component { id: hilComp; HilPlugin {} }

    function componentForPlugin(id) {
        switch (id) {
        case "probe":       return probeComp
        case "build":       return buildComp
        case "peripherals": return periphComp
        case "watch":       return watchComp
        case "rtos":        return rtosComp
        case "console":     return consoleComp
        case "audit":       return auditComp
        case "engine":      return engineComp
        case "trace":       return traceComp
        case "logic":       return logicComp
        case "hil":         return hilComp
        default:            return probeComp
        }
    }

    function shortTabName(p) {
        if (!p) return ""
        switch (p.id) {
        case "probe":       return qsTr("Probe")
        case "build":       return qsTr("Build")
        case "peripherals": return qsTr("SVD")
        case "watch":       return qsTr("Watch")
        case "rtos":    return "RTOS"
        case "console": return qsTr("Console")
        case "audit":   return qsTr("Audit")
        case "engine":  return qsTr("Logs")
        case "trace":   return qsTr("Trace")
        case "logic":   return qsTr("Logic")
        case "hil":     return "HIL"
        default:        return p.name
        }
    }

    Divider {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        orientation: Qt.Vertical
        width: 1
    }

    ResizeHandle {
        id: resizeHandle
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 4
        z: 2
        orientation: Qt.Vertical

        onDraggedDelta: function(delta) {
            root.targetWidth = root.clampWidth(root.targetWidth - delta)
        }
        onDragFinished: {
            Settings.setPluginPanelWidth(root.targetWidth)
        }
    }

    ColumnLayout {
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.leftMargin: 4
        width: Math.max(356, root.targetWidth - 4)
        spacing: 0

        // Single Clean Drawer Header: Underline Tab Bar + Maximize / Close
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 40
            color: Theme.bgPanel

            Divider {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.s2
                anchors.rightMargin: Theme.s2
                spacing: Theme.s1

                Flickable {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentWidth: tabRow.implicitWidth
                    contentHeight: height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    RowLayout {
                        id: tabRow
                        height: parent.height
                        spacing: 2

                        Repeater {
                            model: PluginRegistry.plugins

                            delegate: Item {
                                id: tabBtn
                                required property var modelData
                                readonly property bool isSelected: root.activePlugin === modelData.id
                                readonly property bool pluginEnabled: PluginRegistry.isEnabled(modelData.id)

                                visible: pluginEnabled || isSelected
                                Layout.fillHeight: true
                                implicitWidth: tabInner.implicitWidth + Theme.s2 + 4

                                HoverHandler { id: tabHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler { onTapped: root.pluginSelected(tabBtn.modelData.id) }

                                RowLayout {
                                    id: tabInner
                                    anchors.centerIn: parent
                                    spacing: 4

                                    Icon {
                                        name: tabBtn.modelData.icon
                                        size: 12
                                        color: tabBtn.isSelected ? Theme.accent : Theme.textMuted
                                    }

                                    Text {
                                        text: root.shortTabName(tabBtn.modelData)
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        font.weight: tabBtn.isSelected ? Theme.weightSemiBold : Theme.weightMedium
                                        color: tabBtn.isSelected ? Theme.textPrimary : (tabHover.hovered ? Theme.textPrimary : Theme.textSecondary)
                                    }
                                }

                                Rectangle {
                                    visible: tabBtn.isSelected
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    height: 2
                                    color: Theme.accent
                                }
                            }
                        }
                    }
                }

                IconButton {
                    buttonSize: 26
                    iconSize: 13
                    iconName: Icons.maximize2
                    tooltipText: qsTr("Maximize Panel")
                    onClicked: root.maximizeRequested()
                }

                IconButton {
                    buttonSize: 26
                    iconSize: 13
                    iconName: Icons.close
                    tooltipText: qsTr("Close Panel")
                    onClicked: root.closeRequested()
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            Loader {
                id: pluginLoader
                anchors.fill: parent
                active: root.visible && root.activePlugin.length > 0
                sourceComponent: root.componentForPlugin(root.activePlugin)
                onLoaded: {
                    if (Theme.animationsEnabled && item) {
                        item.opacity = 0.0
                        fadeAnim.target = item
                        fadeAnim.restart()
                    }
                }
            }

            NumberAnimation {
                id: fadeAnim
                property: "opacity"
                from: 0.0
                to: 1.0
                duration: 150
                easing.type: Theme.easingType
            }
        }
    }

    Connections {
        target: pluginLoader.item
        ignoreUnknownSignals: true
        function onToastRequested(msg, level) {
            root.toastRequested(msg, level)
        }
        function onAskAgentRequested(prompt) {
            root.askAgentRequested(prompt)
        }
        function onOpenPluginRequested(pluginId) {
            root.openPluginRequested(pluginId)
        }
    }
}
