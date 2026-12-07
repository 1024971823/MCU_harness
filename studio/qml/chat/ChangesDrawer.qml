pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import McuStudio
import "../components"

AppDialog {
    id: root

    dialogWidth: 880
    iconName: Icons.fileDiff
    iconColor: Theme.accent
    title: qsTr("AI Workspace File Changes")
    subtitle: qsTr("Inspect unified diffs created or modified by AI in this session and revert safely")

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

    property int selectedIndex: 0
    readonly property var changesList: toList(Workbench.workspaceChanges)
    readonly property int effectiveIndex: changesList.length === 0
        ? -1
        : Math.max(0, Math.min(selectedIndex < 0 ? 0 : selectedIndex, changesList.length - 1))
    readonly property var selectedChange: (effectiveIndex >= 0 && effectiveIndex < changesList.length)
        ? changesList[effectiveIndex]
        : null

    onOpened: {
        selectedIndex = 0
        if (!AppInfo.screenshotMode) {
            Workbench.refreshWorkspaceChanges()
        }
    }

    function statusBadgeText(status) {
        if (status === "created") return qsTr("New")
        if (status === "deleted") return qsTr("Deleted")
        return qsTr("Mod")
    }

    function statusBadgeVariant(status) {
        if (status === "created") return "success"
        if (status === "deleted") return "danger"
        return "warning"
    }

    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: 440

        EmptyState {
            anchors.centerIn: parent
            visible: root.changesList.length === 0
            iconName: Icons.fileDiff
            title: qsTr("No modified files in this session")
            description: qsTr("When AI edits or creates workspace files, their diffs and one-click rollback controls appear here.")
        }

        RowLayout {
            anchors.fill: parent
            visible: root.changesList.length > 0
            spacing: Theme.s3

            // Left file list
            Rectangle {
                Layout.preferredWidth: 256
                Layout.fillHeight: true
                radius: Theme.radiusLg
                color: Theme.bgElevated
                border.color: Theme.border
                border.width: 1

                ListView {
                    id: fileList
                    anchors.fill: parent
                    anchors.margins: Theme.s1
                    clip: true
                    spacing: 4
                    model: root.changesList
                    ScrollBar.vertical: AppScrollBar {}

                    delegate: Rectangle {
                        id: fileRow
                        required property int index
                        required property var modelData

                        readonly property bool isSel: index === root.effectiveIndex

                        width: fileList.width
                        height: rowCol.implicitHeight + Theme.s2 * 2
                        radius: Theme.radiusMd
                        color: isSel
                            ? Theme.alpha(Theme.accent, Theme.isDark ? 0.16 : 0.10)
                            : (rowHover.hovered ? Theme.bgHover : "transparent")
                        border.color: isSel ? Theme.alpha(Theme.accent, 0.45) : "transparent"
                        border.width: 1

                        HoverHandler {
                            id: rowHover
                            cursorShape: Qt.PointingHandCursor
                        }
                        TapHandler {
                            onTapped: root.selectedIndex = fileRow.index
                        }

                        ColumnLayout {
                            id: rowCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: Theme.s2
                            anchors.rightMargin: Theme.s2
                            spacing: 4

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s1

                                Text {
                                    Layout.fillWidth: true
                                    text: Utils.basename(String(fileRow.modelData.path || ""))
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textSm
                                    font.weight: Theme.weightSemiBold
                                    color: Theme.textPrimary
                                    elide: Text.ElideRight
                                }

                                Badge {
                                    compact: true
                                    text: root.statusBadgeText(String(fileRow.modelData.status || "modified"))
                                    variant: root.statusBadgeVariant(String(fileRow.modelData.status || "modified"))
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Text {
                                    Layout.fillWidth: true
                                    text: String(fileRow.modelData.path || "")
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textMuted
                                    elide: Text.ElideLeft
                                }

                                Text {
                                    text: "+" + (fileRow.modelData.addedLines || 0) + " -" + (fileRow.modelData.removedLines || 0)
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textSecondary
                                }
                            }
                        }
                    }
                }
            }

            // Right diff viewer
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Theme.s2

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    Icon {
                        name: Icons.fileCode
                        size: 14
                        color: Theme.accent
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.selectedChange ? String(root.selectedChange.path || "") : ""
                        font.family: Theme.fontMono
                        font.pixelSize: Theme.textSm
                        font.weight: Theme.weightSemiBold
                        color: Theme.textPrimary
                        elide: Text.ElideMiddle
                    }

                    AppButton {
                        visible: root.selectedChange !== null
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Icons.rotateCcw
                        text: qsTr("Revert File")
                        onClicked: {
                            if (root.selectedChange && root.selectedChange.path) {
                                Workbench.revertWorkspaceChange(String(root.selectedChange.path))
                            }
                        }
                    }
                }

                DiffView {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    maxHeight: 400
                    diffText: root.selectedChange ? String(root.selectedChange.diff || "") : ""
                }
            }
        }
    }

    footer: [
        AppButton {
            visible: root.changesList.length > 0
            variant: "danger"
            iconName: Icons.rotateCcw
            text: qsTr("Revert All (%1)").arg(root.changesList.length)
            onClicked: Workbench.revertAllWorkspaceChanges()
        },
        Item { Layout.fillWidth: true },
        AppButton {
            variant: "secondary"
            text: qsTr("Close")
            onClicked: root.close()
        }
    ]
}
