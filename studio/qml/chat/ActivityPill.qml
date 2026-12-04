pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root

    signal reviewApprovalRequested()

    property real _nowMs: Date.now()
    readonly property string phase: Workbench.agentPhase || "idle"
    readonly property bool isApproval: phase === "approval"

    readonly property string phaseText: {
        switch (phase) {
        case "waiting":
        case "thinking":
            return qsTr("Deep thinking…")
        case "responding":
            return qsTr("Writing response…")
        case "tool":
            return qsTr("Running %1…").arg(Workbench.currentToolTitle || qsTr("tool"))
        case "approval":
            return qsTr("Waiting for your approval")
        default:
            return qsTr("Working…")
        }
    }

    readonly property string elapsedText: {
        var started = Workbench.turnStartedMs || 0
        var ms = started > 0 ? Math.max(0, _nowMs - started) : 0
        return (ms / 1000.0).toFixed(1) + "s"
    }

    visible: Workbench.turnRunning
    implicitWidth: contentRow.implicitWidth + Theme.s3 * 2
    implicitHeight: visible ? 32 : 0

    Component.onCompleted: _nowMs = Date.now()

    Connections {
        target: Workbench
        function onAgentPhaseChanged() {
            root._nowMs = Date.now()
        }
    }

    Timer {
        interval: 100
        repeat: true
        running: Workbench.turnRunning && root.visible && !AppInfo.screenshotMode
        onTriggered: root._nowMs = Date.now()
    }

    Rectangle {
        id: outerPill
        anchors.centerIn: parent
        width: root.width > 0 ? Math.min(root.width, root.implicitWidth) : root.implicitWidth
        height: 32
        radius: Theme.radiusPill
        color: Theme.bgSurface
        border.color: root.isApproval ? Theme.alpha(Theme.hueAmber, 0.45) : Theme.border
        border.width: 1

        RowLayout {
            id: contentRow
            anchors.centerIn: parent
            spacing: Theme.s2

            Icon {
                visible: root.isApproval
                name: Icons.shieldAlert
                size: 14
                color: Theme.hueAmber
            }

            ShimmerText {
                Layout.maximumWidth: 320
                text: root.phaseText
                active: Workbench.turnRunning && !root.isApproval
                fontSize: Theme.textSm
                fontWeight: Theme.weightMedium
                baseColor: root.isApproval ? Theme.hueAmber : Theme.textSecondary
                highlightColor: root.isApproval ? Theme.hueAmber : Theme.textPrimary
            }

            Text {
                text: root.elapsedText
                font.family: Theme.fontMono
                font.pixelSize: Theme.textXs
                color: root.isApproval ? Theme.hueAmber : Theme.textMuted
            }

            AppButton {
                visible: root.isApproval
                buttonSize: "sm"
                variant: "secondary"
                iconName: Icons.shieldCheck
                text: qsTr("Review")
                onClicked: root.reviewApprovalRequested()
            }

            Rectangle {
                Layout.preferredWidth: 1
                Layout.preferredHeight: 14
                color: Theme.border
            }

            Rectangle {
                id: stopBtn
                implicitWidth: stopRow.implicitWidth + Theme.s2
                implicitHeight: 22
                radius: Theme.radiusPill
                color: stopHover.hovered ? Theme.alpha(Theme.hueRose, 0.14) : "transparent"

                HoverHandler {
                    id: stopHover
                    cursorShape: Qt.PointingHandCursor
                }
                TapHandler {
                    onTapped: Workbench.abortTurn()
                }

                RowLayout {
                    id: stopRow
                    anchors.centerIn: parent
                    spacing: Theme.s1

                    Icon {
                        name: Icons.square
                        size: 10
                        color: Theme.hueRose
                    }

                    Text {
                        text: qsTr("Stop")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textXs
                        font.weight: Theme.weightMedium
                        color: Theme.hueRose
                    }

                    Text {
                        text: "Esc"
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        color: Theme.textMuted
                    }
                }
            }
        }
    }
}
