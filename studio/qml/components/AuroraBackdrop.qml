import QtQuick
import McuStudio

Item {
    id: root
    property bool animated: true
    property real intensity: 1.0

    // Whisper-clean architectural surface backdrop; keeps content unobstructed
    Rectangle {
        anchors.fill: parent
        color: Theme.bgCanvas
    }
}
