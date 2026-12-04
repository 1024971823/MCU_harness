pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property int rowIndex: -1
    property string text: ""
    property bool streaming: false
    property bool expanded: false
    property real durationMs: 0
    property real startedMs: 0

    property real _nowMs: Date.now()
    property real _breathOpacity: 1.0
    property real _ruleOpacity: 1.0
    property int _shownLen: 0

    readonly property bool allowExpand: Settings.showThinking
    readonly property bool showingFullBody: allowExpand && expanded && text.length > 0
    readonly property bool showingTailBody: allowExpand && streaming && !expanded && text.length > 0
    readonly property bool bodyVisible: showingFullBody || showingTailBody

    readonly property string elapsedLabel: {
        var ms = streaming
            ? Math.max(0, (startedMs > 0 ? (_nowMs - startedMs) : 0))
            : Math.max(0, durationMs)
        return (ms / 1000.0).toFixed(1) + "s"
    }

    readonly property string tailText: {
        if (text.length <= 220) return text
        return "…" + text.slice(text.length - 220)
    }

    readonly property string targetBodyText: showingFullBody ? text : tailText
    readonly property string visibleBodyText: (!streaming || !Theme.animationsEnabled || AppInfo.screenshotMode)
        ? targetBodyText
        : targetBodyText.slice(0, Math.min(targetBodyText.length, _shownLen))

    function syncShownLen() {
        var len = targetBodyText.length
        if (!streaming || !Theme.animationsEnabled || AppInfo.screenshotMode) {
            _shownLen = len
        } else if (len < _shownLen) {
            _shownLen = len
        }
    }

    Component.onCompleted: {
        _nowMs = Date.now()
        _shownLen = targetBodyText.length
    }
    onStartedMsChanged: _nowMs = Date.now()
    onTargetBodyTextChanged: syncShownLen()
    onStreamingChanged: syncShownLen()

    implicitHeight: blockRow.height

    Timer {
        interval: 100
        repeat: true
        running: root.streaming && root.visible && !AppInfo.screenshotMode
        onTriggered: root._nowMs = Date.now()
    }

    Timer {
        interval: 16
        repeat: true
        running: root.streaming && root.bodyVisible && root.visible && Theme.animationsEnabled && !AppInfo.screenshotMode && root._shownLen < root.targetBodyText.length
        onTriggered: {
            var targetLen = root.targetBodyText.length
            var step = Math.max(1, Math.ceil((targetLen - root._shownLen) / 4))
            root._shownLen = Math.min(targetLen, root._shownLen + step)
        }
    }

    SequentialAnimation on _breathOpacity {
        running: root.streaming && root.bodyVisible && root.visible && Theme.animationsEnabled && !AppInfo.screenshotMode
        loops: Animation.Infinite
        NumberAnimation { from: 0.78; to: 1.0; duration: 950; easing.type: Easing.InOutSine }
        NumberAnimation { from: 1.0; to: 0.78; duration: 950; easing.type: Easing.InOutSine }
    }

    SequentialAnimation on _ruleOpacity {
        running: root.streaming && root.bodyVisible && root.visible && Theme.animationsEnabled && !AppInfo.screenshotMode
        loops: Animation.Infinite
        NumberAnimation { from: 0.50; to: 0.95; duration: 950; easing.type: Easing.InOutSine }
        NumberAnimation { from: 0.95; to: 0.50; duration: 950; easing.type: Easing.InOutSine }
    }

    Column {
        id: blockRow
        width: parent.width
        spacing: Theme.s1 + 2

        // Clickable header row
        Item {
            id: headerItem
            width: parent.width
            height: headerRow.implicitHeight + Theme.s1

            HoverHandler {
                id: headerHover
                enabled: root.allowExpand
                cursorShape: root.allowExpand ? Qt.PointingHandCursor : Qt.ArrowCursor
            }

            TapHandler {
                enabled: root.allowExpand
                onTapped: {
                    if (root.rowIndex >= 0) {
                        Workbench.messagesModel.setExpanded(root.rowIndex, !root.expanded)
                    }
                }
            }

            RowLayout {
                id: headerRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.s2

                ShimmerText {
                    visible: root.streaming
                    text: qsTr("Deep thinking")
                    active: root.streaming
                    fontSize: Theme.textSm
                    fontWeight: Theme.weightMedium
                    baseColor: Theme.textSecondary
                    highlightColor: Theme.textPrimary
                }

                Text {
                    visible: root.streaming
                    text: root.elapsedLabel
                    font.family: Theme.fontMono
                    font.pixelSize: Theme.textXs
                    color: Theme.textMuted
                }

                Text {
                    visible: !root.streaming
                    text: qsTr("Deeply thought (%1)").arg(root.elapsedLabel)
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textSm
                    font.weight: Theme.weightMedium
                    color: headerHover.hovered ? Theme.textPrimary : Theme.textSecondary
                }

                Icon {
                    visible: !root.streaming && root.allowExpand
                    name: root.expanded ? Icons.chevronDown : Icons.chevronRight
                    size: 13
                    color: headerHover.hovered ? Theme.textPrimary : Theme.textMuted
                }

                Item { Layout.fillWidth: true }
            }
        }

        // Body row with vertical quote rule spanning only the reasoning body
        Item {
            visible: root.bodyVisible
            width: parent.width
            height: bodyText.implicitHeight

            Rectangle {
                id: gradientRule
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.topMargin: 3
                anchors.bottomMargin: 3
                width: 2
                radius: 1
                color: root.streaming ? Theme.alpha(Theme.accent, 0.55) : Theme.borderStrong
                opacity: root.streaming ? root._ruleOpacity : 1.0
            }

            Text {
                id: bodyText
                anchors.left: gradientRule.right
                anchors.right: parent.right
                anchors.leftMargin: Theme.s3
                text: root.visibleBodyText
                wrapMode: Text.Wrap
                font.family: Theme.fontSans
                font.pixelSize: Theme.textSm
                lineHeight: 1.55
                color: root.showingFullBody ? Theme.textSecondary : Theme.textMuted
                opacity: root.streaming ? root._breathOpacity : 1.0
            }
        }
    }
}
