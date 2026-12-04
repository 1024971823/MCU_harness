pragma ComponentBehavior: Bound
import QtQuick
import McuStudio

Item {
    id: root

    property string text: ""
    property bool active: true
    property string fontFamily: Theme.fontSans
    property int fontSize: Theme.textBase
    property int fontWeight: Theme.weightMedium
    property color baseColor: Theme.textSecondary
    property color highlightColor: Theme.textPrimary
    property int duration: 1500
    property int elide: Text.ElideRight

    property real _phase: AppInfo.screenshotMode ? 0.48 : -0.35

    clip: true
    implicitWidth: baseText.implicitWidth
    implicitHeight: baseText.implicitHeight

    NumberAnimation on _phase {
        from: -0.35
        to: 1.35
        duration: root.duration
        loops: Animation.Infinite
        easing.type: Easing.InOutSine
        running: root.active && root.visible && Theme.animationsEnabled && !AppInfo.screenshotMode
    }

    Text {
        id: baseText
        anchors.verticalCenter: parent.verticalCenter
        width: root.width > 0 ? Math.min(implicitWidth, root.width) : implicitWidth
        text: root.text
        font.family: root.fontFamily
        font.pixelSize: root.fontSize
        font.weight: root.fontWeight
        color: root.baseColor
        elide: root.elide
    }

    // Soft outer shimmer window
    Item {
        id: softMask
        visible: root.active && baseText.width > 0
        clip: true
        anchors.top: baseText.top
        anchors.bottom: baseText.bottom
        readonly property real bandW: Math.max(44, baseText.width * 0.42)
        x: (baseText.width * root._phase) - bandW * 0.5
        width: bandW
        opacity: 0.42

        Text {
            x: -softMask.x
            width: baseText.width
            height: baseText.height
            text: root.text
            font.family: root.fontFamily
            font.pixelSize: root.fontSize
            font.weight: root.fontWeight
            color: root.highlightColor
            elide: root.elide
        }
    }

    // Crisp inner shimmer highlight
    Item {
        id: coreMask
        visible: root.active && baseText.width > 0
        clip: true
        anchors.top: baseText.top
        anchors.bottom: baseText.bottom
        readonly property real bandW: Math.max(22, baseText.width * 0.22)
        x: (baseText.width * root._phase) - bandW * 0.5
        width: bandW
        opacity: 0.92

        Text {
            x: -coreMask.x
            width: baseText.width
            height: baseText.height
            text: root.text
            font.family: root.fontFamily
            font.pixelSize: root.fontSize
            font.weight: root.fontWeight
            color: root.highlightColor
            elide: root.elide
        }
    }
}
