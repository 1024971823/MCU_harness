import QtQuick
import QtQuick.Layouts
import McuStudio

Item {
    id: root
    property string title: ""
    property string unitLabel: "%"
    // Array of { label: string, pct: real (0..100), detail: string, color: color }
    property var items: []
    property real warnThreshold: 70
    property real dangerThreshold: 85

    implicitWidth: 320
    implicitHeight: chartCol.implicitHeight

    onItemsChanged: thresholdOverlay.requestPaint()

    Connections {
        target: Theme
        function onIsDarkChanged() { thresholdOverlay.requestPaint() }
    }

    ColumnLayout {
        id: chartCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Theme.s2

        // Header + Legend
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2

            Text {
                visible: root.title.length > 0
                Layout.fillWidth: true
                text: root.title
                font.family: Theme.fontMono
                font.pixelSize: Theme.textXs
                font.weight: Theme.weightSemiBold
                color: Theme.textSecondary
                elide: Text.ElideRight
            }

            RowLayout {
                spacing: Theme.s2

                Rectangle {
                    width: 8; height: 2; color: Theme.hueAmber
                }
                Text {
                    text: root.warnThreshold + root.unitLabel
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    color: Theme.textMuted
                }

                Rectangle {
                    width: 8; height: 2; color: Theme.hueRose
                }
                Text {
                    text: root.dangerThreshold + root.unitLabel
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    color: Theme.textMuted
                }
            }
        }

        // Bars + threshold reference overlay
        Item {
            id: plotArea
            Layout.fillWidth: true
            implicitHeight: barsCol.implicitHeight

            ColumnLayout {
                id: barsCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                spacing: Theme.s1 + 2

                Repeater {
                    model: root.items || []

                    delegate: RowLayout {
                        id: barRow
                        required property var modelData
                        readonly property real pctVal: Math.max(0, Math.min(100, Number(modelData.pct || 0)))
                        readonly property color barClr: modelData.color
                            ? modelData.color
                            : (pctVal >= root.dangerThreshold ? Theme.hueRose : (pctVal >= root.warnThreshold ? Theme.hueAmber : Theme.hueEmerald))

                        Layout.fillWidth: true
                        spacing: Theme.s2

                        Text {
                            Layout.preferredWidth: 102
                            text: barRow.modelData.label || ""
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textXs
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }

                        // Bar track (aligned cleanly for threshold overlay)
                        Rectangle {
                            id: track
                            Layout.fillWidth: true
                            Layout.minimumWidth: 60
                            implicitHeight: 14
                            radius: Theme.radiusSm
                            color: Theme.bgElevated
                            border.color: Theme.borderSubtle
                            border.width: 1
                            clip: true

                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.margins: 1
                                width: Math.max(barRow.pctVal > 0 ? 4 : 0, (parent.width - 2) * (barRow.pctVal / 100.0))
                                radius: Theme.radiusSm - 1
                                color: barRow.barClr

                                Behavior on width {
                                    enabled: Theme.animationsEnabled
                                    NumberAnimation {
                                        duration: Theme.animSlow
                                        easing.type: Theme.easingType
                                    }
                                }
                            }
                        }

                        Text {
                            Layout.preferredWidth: 46
                            horizontalAlignment: Text.AlignRight
                            text: (barRow.modelData.detail && barRow.modelData.detail.length > 0)
                                ? barRow.modelData.detail
                                : (barRow.pctVal.toFixed(0) + root.unitLabel)
                            font.family: Theme.fontMono
                            font.pixelSize: Theme.textXs
                            font.weight: Theme.weightSemiBold
                            color: barRow.barClr
                        }
                    }
                }
            }

            // Threshold vertical dashed markers aligned over the track columns
            Canvas {
                id: thresholdOverlay
                visible: (root.items || []).length > 0 && width > 180
                x: 102 + Theme.s2
                y: 0
                width: Math.max(0, parent.width - (102 + Theme.s2 + Theme.s2 + 46))
                height: parent.height
                Component.onCompleted: requestPaint()
                onWidthChanged: requestPaint()
                onHeightChanged: requestPaint()

                onPaint: {
                    if (width <= 0 || height <= 0) return
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)

                    var markers = [
                        { pct: root.warnThreshold, clr: Theme.alpha(Theme.hueAmber, 0.75).toString() },
                        { pct: root.dangerThreshold, clr: Theme.alpha(Theme.hueRose, 0.80).toString() }
                    ]
                    for (var m = 0; m < markers.length; ++m) {
                        var px = Math.round((markers[m].pct / 100.0) * width) + 0.5
                        ctx.strokeStyle = markers[m].clr
                        ctx.lineWidth = 1
                        ctx.beginPath()
                        for (var py = 0; py < height; py += 6) {
                            ctx.moveTo(px, py)
                            ctx.lineTo(px, Math.min(height, py + 3))
                        }
                        ctx.stroke()
                    }
                }
            }
        }
    }
}
