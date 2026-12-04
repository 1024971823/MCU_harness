pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property string text: ""
    property bool streaming: false
    property string timestamp: ""
    property bool isLastAssistantAnswer: false

    property int _shownLen: 0
    property bool _copied: false

    readonly property string _visibleText: (!streaming || !Theme.animationsEnabled || AppInfo.screenshotMode)
        ? text
        : text.slice(0, Math.min(text.length, _shownLen))

    function syncShownLen() {
        var len = text.length
        if (!streaming || !Theme.animationsEnabled || AppInfo.screenshotMode) {
            _shownLen = len
        } else if (len < _shownLen) {
            _shownLen = len
        }
    }

    Component.onCompleted: _shownLen = text.length
    onTextChanged: syncShownLen()
    onStreamingChanged: syncShownLen()

    implicitHeight: contentCol.height

    Timer {
        interval: 16
        repeat: true
        running: root.streaming && root.visible && Theme.animationsEnabled && !AppInfo.screenshotMode && root._shownLen < root.text.length
        onTriggered: {
            var targetLen = root.text.length
            var step = Math.max(1, Math.ceil((targetLen - root._shownLen) / 4))
            root._shownLen = Math.min(targetLen, root._shownLen + step)
        }
    }

    Timer {
        id: copyTimer
        interval: 1500
        onTriggered: root._copied = false
    }

    HoverHandler {
        id: hoverHandler
    }

    Column {
        id: contentCol
        width: parent.width
        spacing: Theme.s1 + 2

        ShimmerText {
            visible: root.streaming && root.text.length === 0
            width: Math.min(implicitWidth, parent.width)
            text: qsTr("Deep thinking…")
            active: root.streaming && root.text.length === 0
            fontSize: Theme.textBase
            fontWeight: Theme.weightMedium
            baseColor: Theme.textSecondary
            highlightColor: Theme.textPrimary
        }

        MarkdownText {
            id: mdText
            visible: root.text.length > 0
            width: parent.width
            font.pixelSize: Theme.chatTextSize
            text: root._visibleText
        }

        ShimmerText {
            visible: root.streaming && root.text.length > 0
            width: Math.min(implicitWidth, parent.width)
            text: qsTr("Generating…")
            active: root.streaming && root.text.length > 0
            fontSize: Theme.textXs
            fontWeight: Theme.weightMedium
            baseColor: Theme.textMuted
            highlightColor: Theme.textPrimary
        }

        RowLayout {
            id: actionRow
            width: parent.width
            spacing: Theme.s2
            opacity: (!root.streaming && (hoverHandler.hovered || copyBtn.hovered || retryBtn.hovered || root._copied)) ? 1.0 : 0.0
            visible: !root.streaming

            Behavior on opacity {
                NumberAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
            }

            IconButton {
                id: copyBtn
                buttonSize: 24
                iconSize: 13
                iconName: root._copied ? Icons.check : Icons.copy
                iconColor: root._copied ? Theme.success : Theme.textSecondary
                tooltipText: root._copied ? qsTr("Copied") : qsTr("Copy response")
                enabled: actionRow.opacity > 0.1
                onClicked: {
                    Utils.copyToClipboard(root.text)
                    root._copied = true
                    copyTimer.restart()
                }
            }

            IconButton {
                id: retryBtn
                visible: root.isLastAssistantAnswer && !Workbench.turnRunning
                buttonSize: 24
                iconSize: 13
                iconName: Icons.rotateCcw
                tooltipText: qsTr("Retry last prompt")
                enabled: actionRow.opacity > 0.1
                onClicked: Workbench.retryLastTurn()
            }

            Text {
                visible: root.timestamp.length > 0
                text: root.timestamp
                font.family: Theme.fontMono
                font.pixelSize: Theme.textXs
                color: Theme.textMuted
            }

            Item { Layout.fillWidth: true }
        }
    }
}
