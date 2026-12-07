pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

Popup {
    id: root

    signal mentionSelected(string token)

    padding: Theme.s1 + 2
    modal: false
    focus: false
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent

    function toList(v) {
        if (!v) return []
        if (Array.isArray(v)) return v
        if (typeof v === "object" && v.length !== undefined) {
            var arr = []
            for (var i = 0; i < v.length; ++i) arr.push(v[i])
            return arr
        }
        return []
    }

    readonly property var itemsList: toList(Workbench.contextSuggestions)

    onItemsListChanged: {
        if (itemsList.length > 0) {
            listView.currentIndex = 0
        } else {
            listView.currentIndex = -1
        }
    }

    function moveUp() {
        if (listView.count === 0) return
        listView.currentIndex = (listView.currentIndex - 1 + listView.count) % listView.count
        listView.positionViewAtIndex(listView.currentIndex, ListView.Contain)
    }

    function moveDown() {
        if (listView.count === 0) return
        listView.currentIndex = (listView.currentIndex + 1) % listView.count
        listView.positionViewAtIndex(listView.currentIndex, ListView.Contain)
    }

    function acceptCurrent() {
        if (!opened || listView.count === 0) return false
        var idx = listView.currentIndex >= 0 ? listView.currentIndex : 0
        if (idx >= 0 && idx < itemsList.length) {
            var chosen = itemsList[idx]
            root.close()
            root.mentionSelected(String(chosen.token || ""))
            return true
        }
        return false
    }

    function iconForItem(item) {
        var k = String(item.kind || "")
        if (k === "file") return Icons.fileCode
        if (k === "symbol") return Icons.variable
        var tok = String(item.token || "")
        if (tok === "@rtos") return Icons.layers
        if (tok === "@fault") return Icons.bug
        return Icons.terminal
    }

    function hueForItem(item) {
        var k = String(item.kind || "")
        if (k === "file") return Theme.hueIndigo
        if (k === "symbol") return Theme.hueCyan
        var tok = String(item.token || "")
        if (tok === "@rtos") return Theme.hueViolet
        if (tok === "@fault") return Theme.hueRose
        return Theme.accent
    }

    background: Rectangle {
        radius: Theme.radiusXl
        color: Theme.bgSurface
        border.color: Theme.borderStrong
        border.width: 1
    }

    contentItem: ColumnLayout {
        spacing: Theme.s1

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s2
            Layout.rightMargin: Theme.s2
            Layout.topMargin: Theme.s1
            spacing: Theme.s2

            Icon {
                name: Icons.atSign
                size: 13
                color: Theme.accent
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("Attach Context (@file, @symbol, @rtos, @rtt, @fault)")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textXs
                font.weight: Theme.weightSemiBold
                color: Theme.textMuted
                elide: Text.ElideRight
            }

            Text {
                text: qsTr("↑↓ Select · Enter")
                font.family: Theme.fontMono
                font.pixelSize: 10
                color: Theme.textMuted
            }
        }

        ListView {
            id: listView
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(260, Math.max(38, contentHeight))
            clip: true
            spacing: 2
            model: root.itemsList
            ScrollBar.vertical: AppScrollBar {}

            delegate: Rectangle {
                id: rowItem
                required property int index
                required property var modelData

                readonly property color hue: root.hueForItem(modelData)
                readonly property string iconName: root.iconForItem(modelData)
                readonly property bool isCurrent: listView.currentIndex === index

                width: listView.width
                height: rowLayout.implicitHeight + Theme.s1 * 2 + 2
                radius: Theme.radiusMd
                color: isCurrent
                    ? Theme.alpha(rowItem.hue, Theme.isDark ? 0.16 : 0.11)
                    : (rowHover.hovered ? Theme.bgHover : "transparent")
                border.color: isCurrent ? Theme.alpha(rowItem.hue, 0.35) : "transparent"
                border.width: 1

                HoverHandler {
                    id: rowHover
                    cursorShape: Qt.PointingHandCursor
                    onHoveredChanged: {
                        if (hovered) {
                            listView.currentIndex = rowItem.index
                        }
                    }
                }

                TapHandler {
                    onTapped: {
                        root.close()
                        root.mentionSelected(String(rowItem.modelData.token || ""))
                    }
                }

                RowLayout {
                    id: rowLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: Theme.s2
                    anchors.rightMargin: Theme.s2
                    spacing: Theme.s2

                    IconChip {
                        size: 24
                        icon: rowItem.iconName
                        hue: rowItem.hue
                    }

                    Text {
                        text: String(rowItem.modelData.token || "")
                        font.family: Theme.fontMono
                        font.pixelSize: Theme.textSm
                        font.weight: Theme.weightSemiBold
                        color: rowItem.hue
                        Layout.maximumWidth: 220
                        elide: Text.ElideMiddle
                    }

                    Text {
                        Layout.fillWidth: true
                        text: String(rowItem.modelData.detail || rowItem.modelData.label || "")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textXs
                        color: Theme.textMuted
                        elide: Text.ElideMiddle
                    }
                }
            }
        }
    }
}
