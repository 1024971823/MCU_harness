pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    signal openPluginRequested(string pluginId)

    property string searchText: ""
    property string selectedCategory: "all"

    readonly property var categories: [
        { id: "all",           label: qsTr("All"),           hue: Theme.accent },
        { id: "hardware",      label: qsTr("Hardware"),      hue: Theme.accent },
        { id: "debug",         label: qsTr("Debug"),         hue: Theme.accent },
        { id: "safety",        label: qsTr("Safety"),        hue: Theme.accent },
        { id: "observability", label: qsTr("Observability"), hue: Theme.accent }
    ]

    function matchesPlugin(p) {
        if (selectedCategory !== "all" && p.category !== selectedCategory) return false
        var q = searchText.trim().toLowerCase()
        if (q.length === 0) return true
        if ((p.name || "").toLowerCase().indexOf(q) !== -1) return true
        if ((p.description || "").toLowerCase().indexOf(q) !== -1) return true
        if ((p.category || "").toLowerCase().indexOf(q) !== -1) return true
        var tags = p.tags || []
        for (var i = 0; i < tags.length; ++i) {
            if (String(tags[i]).toLowerCase().indexOf(q) !== -1) return true
        }
        return false
    }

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

                // Clean Header + Search
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s4

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Text {
                            text: qsTr("Hardware & Analysis Tools")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textXl
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                        }
                        Text {
                            text: qsTr("Inspect SWD probes, Live Watch variables, RTOS tasks, RTT streams, and safety logs")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textSm
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    SearchField {
                        Layout.preferredWidth: 280
                        placeholderText: qsTr("Filter tools...")
                        text: root.searchText
                        onTextEdited: root.searchText = text
                        onCleared: root.searchText = ""
                    }
                }

                // Category tabs
                Flow {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    Repeater {
                        model: root.categories

                        delegate: Chip {
                            id: catChip
                            required property var modelData
                            text: modelData.label
                            hue: Theme.accent
                            checkable: false
                            active: root.selectedCategory === modelData.id
                            onClicked: root.selectedCategory = catChip.modelData.id
                        }
                    }
                }

                // Built-in Tools Grid
                GridLayout {
                    Layout.fillWidth: true
                    columns: Math.max(1, Math.floor((width + Theme.s4) / (300 + Theme.s4)))
                    columnSpacing: Theme.s4
                    rowSpacing: Theme.s4

                    Repeater {
                        model: PluginRegistry.plugins

                        delegate: Rectangle {
                            id: pluginCard
                            required property var modelData
                            readonly property bool enabledInSettings: PluginRegistry.isEnabled(modelData.id)
                            readonly property bool matches: root.matchesPlugin(modelData)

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
                                    spacing: Theme.s2 + 2

                                    Icon {
                                        name: pluginCard.modelData.icon
                                        size: 16
                                        color: Theme.accent
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: pluginCard.modelData.name
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textMd
                                        font.weight: Theme.weightSemiBold
                                        color: Theme.textPrimary
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        text: PluginRegistry.categoryLabel(pluginCard.modelData.category)
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textMuted
                                    }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: pluginCard.modelData.description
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

                                    AppSwitch {
                                        checked: pluginCard.enabledInSettings
                                        onToggled: Settings.setPluginEnabled(pluginCard.modelData.id, checked)
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: pluginCard.enabledInSettings ? qsTr("Enabled") : qsTr("Disabled")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: pluginCard.enabledInSettings ? Theme.textSecondary : Theme.textMuted
                                    }

                                    AppButton {
                                        buttonSize: "sm"
                                        variant: "secondary"
                                        iconName: Icons.panelRightOpen
                                        text: qsTr("Open")
                                        onClicked: root.openPluginRequested(pluginCard.modelData.id)
                                    }
                                }
                            }
                        }
                    }
                }

                Divider {
                    visible: PluginRegistry.comingSoon.length > 0
                    Layout.fillWidth: true
                }

                // Upcoming Modules
                ColumnLayout {
                    visible: PluginRegistry.comingSoon.length > 0
                    Layout.fillWidth: true
                    spacing: Theme.s3

                    Text {
                        text: qsTr("Coming Soon")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textMd
                        font.weight: Theme.weightMedium
                        color: Theme.textPrimary
                    }

                    GridLayout {
                        Layout.fillWidth: true
                        columns: Math.max(1, Math.floor((width + Theme.s3) / (300 + Theme.s3)))
                        columnSpacing: Theme.s3
                        rowSpacing: Theme.s3

                        Repeater {
                            model: PluginRegistry.comingSoon

                            delegate: Rectangle {
                                id: soonCard
                                required property var modelData
                                readonly property bool matches: root.matchesPlugin(modelData)

                                visible: matches
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                implicitHeight: soonCol.implicitHeight + Theme.s3 * 2
                                radius: Theme.radiusLg
                                color: Theme.bgSurface
                                border.color: Theme.border
                                border.width: 1
                                opacity: 0.72

                                ColumnLayout {
                                    id: soonCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s3
                                    spacing: Theme.s1 + 2

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Icon {
                                            name: soonCard.modelData.icon
                                            size: 15
                                            color: Theme.textSecondary
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: soonCard.modelData.name
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textSm
                                            font.weight: Theme.weightMedium
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            text: qsTr("Planned")
                                            font.family: Theme.fontSans
                                            font.pixelSize: Theme.textXs
                                            color: Theme.textMuted
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: soonCard.modelData.description
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textSecondary
                                        wrapMode: Text.WordWrap
                                        maximumLineCount: 2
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
