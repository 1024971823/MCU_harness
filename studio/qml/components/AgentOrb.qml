import QtQuick
import McuStudio

Item {
    id: root
    property int size: 32
    property bool animated: false
    property bool spinning: false
    property string icon: Icons.sparkles
    property bool squircle: false

    readonly property int coreRadius: squircle ? Math.max(5, Math.round(size * 0.24)) : size / 2

    implicitWidth: size
    implicitHeight: size

    // Technical calibration outer ring
    Rectangle {
        id: halo
        anchors.centerIn: parent
        width: root.size + Math.max(6, Math.round(root.size * 0.22))
        height: width
        radius: root.squircle ? root.coreRadius + 3 : width / 2
        color: "transparent"
        border.color: Theme.alpha(Theme.accent, root.animated ? 0.42 : 0.26)
        border.width: 1

        SequentialAnimation on opacity {
            running: root.animated && root.visible && Theme.animationsEnabled
            loops: Animation.Infinite
            NumberAnimation { from: 0.40; to: 0.92; duration: 1500; easing.type: Easing.InOutSine }
            NumberAnimation { from: 0.92; to: 0.40; duration: 1500; easing.type: Easing.InOutSine }
        }
    }

    // Orbiting telemetry node when active/spinning
    Item {
        id: spinRing
        anchors.centerIn: parent
        width: root.size + 6
        height: width
        visible: root.spinning

        Rectangle {
            anchors.fill: parent
            radius: root.squircle ? root.coreRadius + 3 : width / 2
            color: "transparent"
            border.width: 1.5
            border.color: Theme.alpha(Theme.hueCyan, 0.72)
        }

        Rectangle {
            width: Math.max(5, Math.round(root.size * 0.18))
            height: width
            radius: width / 2
            color: Theme.accent
            anchors.top: parent.top
            anchors.topMargin: -1
            anchors.horizontalCenter: parent.horizontalCenter
        }

        RotationAnimation on rotation {
            from: 0
            to: 360
            duration: 1800
            loops: Animation.Infinite
            running: root.spinning && root.visible && Theme.animationsEnabled
        }
    }

    // Core Rhine International Orange -> Orbital Teal technical core
    Rectangle {
        id: core
        anchors.fill: parent
        radius: root.coreRadius
        border.color: Theme.alpha("#FFFFFF", 0.24)
        border.width: 1

        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Theme.brandA }
            GradientStop { position: 0.6; color: Theme.brandB }
            GradientStop { position: 1.0; color: Theme.brandC }
        }

        Icon {
            anchors.centerIn: parent
            name: root.icon
            size: Math.max(11, Math.round(root.size * 0.48))
            color: Theme.textOnAccent
        }
    }
}
