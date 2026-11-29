import QtQuick
import QtQuick.Layouts
import McuStudio

Item {
    id: root
    property int size: 108
    property real value: 0.0          // 0..100
    property color accentColor: Theme.accent
    property string label: ""
    property string valueText: ""
    property string subText: ""
    property bool showTicks: true

    property real animatedValue: Math.max(0, Math.min(100, value))

    Behavior on animatedValue {
        enabled: Theme.animationsEnabled
        NumberAnimation {
            duration: Theme.animSlow
            easing.type: Theme.easingType
        }
    }

    onValueChanged: animatedValue = Math.max(0, Math.min(100, value))
    onAnimatedValueChanged: gaugeCanvas.requestPaint()
    onAccentColorChanged: gaugeCanvas.requestPaint()
    onSizeChanged: gaugeCanvas.requestPaint()

    Connections {
        target: Theme
        function onIsDarkChanged() { gaugeCanvas.requestPaint() }
    }

    implicitWidth: size
    implicitHeight: size + (label.length > 0 ? labelTxt.implicitHeight + 6 : 0)

    ColumnLayout {
        anchors.fill: parent
        spacing: 6

        Item {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: root.size
            Layout.preferredHeight: root.size

            Canvas {
                id: gaugeCanvas
                anchors.fill: parent
                Component.onCompleted: requestPaint()
                onWidthChanged: requestPaint()
                onHeightChanged: requestPaint()

                onPaint: {
                    if (width <= 0 || height <= 0) return
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)

                    var cx = width / 2
                    var cy = height / 2
                    var u = Math.min(width, height)
                    var radius = u * 0.39
                    var strokeW = Math.max(5, u * 0.075)
                    var startAng = Math.PI * 0.75
                    var fullSpan = Math.PI * 1.5
                    var clamped = Math.max(0, Math.min(100, root.animatedValue))

                    // Outer technical tick marks
                    if (root.showTicks) {
                        var tickR0 = radius + strokeW * 0.78
                        var tickR1 = radius + strokeW * 1.15
                        var ticks = 20
                        for (var i = 0; i <= ticks; ++i) {
                            var frac = i / ticks
                            var ang = startAng + frac * fullSpan
                            var isMajor = (i % 5 === 0)
                            ctx.strokeStyle = (frac * 100 <= clamped && clamped > 0)
                                ? Theme.alpha(root.accentColor, isMajor ? 0.85 : 0.45).toString()
                                : Theme.alpha(Theme.textMuted, isMajor ? 0.45 : 0.22).toString()
                            ctx.lineWidth = isMajor ? 1.5 : 1.0
                            ctx.beginPath()
                            ctx.moveTo(cx + Math.cos(ang) * tickR0, cy + Math.sin(ang) * tickR0)
                            ctx.lineTo(cx + Math.cos(ang) * (isMajor ? tickR1 + 1.5 : tickR1), cy + Math.sin(ang) * (isMajor ? tickR1 + 1.5 : tickR1))
                            ctx.stroke()
                        }
                    }

                    // Background track arc
                    ctx.lineCap = "round"
                    ctx.lineWidth = strokeW
                    ctx.strokeStyle = Theme.alpha(Theme.borderStrong, Theme.isDark ? 0.45 : 0.35).toString()
                    ctx.beginPath()
                    ctx.arc(cx, cy, radius, startAng, startAng + fullSpan)
                    ctx.stroke()

                    // Value sweep arc
                    if (clamped > 0.2) {
                        var endAng = startAng + (clamped / 100.0) * fullSpan
                        ctx.strokeStyle = root.accentColor.toString()
                        ctx.beginPath()
                        ctx.arc(cx, cy, radius, startAng, endAng)
                        ctx.stroke()

                        // Endpoint calibration node
                        ctx.fillStyle = Theme.bgSurface.toString()
                        ctx.beginPath()
                        ctx.arc(cx + Math.cos(endAng) * radius, cy + Math.sin(endAng) * radius, strokeW * 0.32, 0, Math.PI * 2)
                        ctx.fill()
                    }
                }
            }

            Column {
                anchors.centerIn: parent
                spacing: 1
                width: root.size * 0.62

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.valueText.length > 0 ? root.valueText : (Math.round(root.value) + "%")
                    font.family: Theme.fontMono
                    font.pixelSize: Math.max(12, Math.round(root.size * 0.175))
                    font.weight: Theme.weightBold
                    color: Theme.textPrimary
                    elide: Text.ElideRight
                }

                Text {
                    visible: root.subText.length > 0
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.subText
                    font.family: Theme.fontMono
                    font.pixelSize: Math.max(9, Math.round(root.size * 0.095))
                    color: Theme.textMuted
                    elide: Text.ElideRight
                }
            }
        }

        Text {
            id: labelTxt
            visible: root.label.length > 0
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: root.label
            font.family: Theme.fontMono
            font.pixelSize: Theme.textXs
            font.weight: Theme.weightMedium
            color: Theme.textSecondary
            elide: Text.ElideRight
        }
    }
}
