import QtQuick
import McuStudio

Item {
    id: root
    property int size: 32
    property color accentColor: Theme.accent
    property color inkColor: Theme.textPrimary
    property bool animated: false

    implicitWidth: size
    implicitHeight: size

    property real orbitAngle: 0

    NumberAnimation on orbitAngle {
        from: 0
        to: 360
        duration: 24000
        loops: Animation.Infinite
        running: root.animated && root.visible && Theme.animationsEnabled
    }

    onSizeChanged: { emblemCanvas.requestPaint(); orbitCanvas.requestPaint() }
    onAccentColorChanged: { emblemCanvas.requestPaint(); orbitCanvas.requestPaint() }
    onInkColorChanged: { emblemCanvas.requestPaint(); orbitCanvas.requestPaint() }

    Connections {
        target: Theme
        function onIsDarkChanged() {
            emblemCanvas.requestPaint()
            orbitCanvas.requestPaint()
        }
    }

    // Rotating outer orbital calibration ring
    Canvas {
        id: orbitCanvas
        anchors.fill: parent
        rotation: root.orbitAngle
        Component.onCompleted: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
            if (width <= 0 || height <= 0) return
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            var cx = width / 2
            var cy = height / 2
            var r = Math.min(cx, cy) * 0.90

            ctx.lineWidth = Math.max(1.0, width * 0.032)
            ctx.strokeStyle = Theme.alpha(root.inkColor, 0.24).toString()

            // Calibrated dashed quadrants
            var gaps = [0.22, 0.22]
            for (var q = 0; q < 4; ++q) {
                var a0 = q * (Math.PI / 2) + gaps[0]
                var a1 = (q + 1) * (Math.PI / 2) - gaps[1]
                ctx.beginPath()
                ctx.arc(cx, cy, r, a0, a1)
                ctx.stroke()
            }

            // Cardinal tick notches
            ctx.strokeStyle = root.accentColor.toString()
            ctx.lineWidth = Math.max(1.2, width * 0.04)
            var tickLen = Math.max(2.5, r * 0.14)
            for (var t = 0; t < 4; ++t) {
                var ang = t * (Math.PI / 2)
                var x0 = cx + Math.cos(ang) * (r - tickLen * 0.4)
                var y0 = cy + Math.sin(ang) * (r - tickLen * 0.4)
                var x1 = cx + Math.cos(ang) * (r + tickLen * 0.4)
                var y1 = cy + Math.sin(ang) * (r + tickLen * 0.4)
                ctx.beginPath()
                ctx.moveTo(x0, y0)
                ctx.lineTo(x1, y1)
                ctx.stroke()
            }
        }
    }

    // Geometric Rhine Lab Owl / Orbital Insignia
    Canvas {
        id: emblemCanvas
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

            // Symmetrical orbital chevrons / geometric owl wings
            ctx.lineCap = "round"
            ctx.lineJoin = "miter"
            ctx.lineWidth = Math.max(1.4, u * 0.055)
            ctx.strokeStyle = root.inkColor.toString()

            // Left wing arc & chevron
            ctx.beginPath()
            ctx.moveTo(cx - u * 0.08, cy - u * 0.24)
            ctx.lineTo(cx - u * 0.28, cy - u * 0.08)
            ctx.lineTo(cx - u * 0.18, cy + u * 0.21)
            ctx.lineTo(cx - u * 0.05, cy + u * 0.27)
            ctx.stroke()

            // Right wing arc & chevron
            ctx.beginPath()
            ctx.moveTo(cx + u * 0.08, cy - u * 0.24)
            ctx.lineTo(cx + u * 0.28, cy - u * 0.08)
            ctx.lineTo(cx + u * 0.18, cy + u * 0.21)
            ctx.lineTo(cx + u * 0.05, cy + u * 0.27)
            ctx.stroke()

            // Inner telemetry optical brows
            ctx.strokeStyle = Theme.alpha(root.inkColor, 0.55).toString()
            ctx.lineWidth = Math.max(1.1, u * 0.036)
            ctx.beginPath()
            ctx.moveTo(cx - u * 0.17, cy - u * 0.04)
            ctx.lineTo(cx - u * 0.08, cy + u * 0.03)
            ctx.moveTo(cx + u * 0.17, cy - u * 0.04)
            ctx.lineTo(cx + u * 0.08, cy + u * 0.03)
            ctx.stroke()

            // Central Rhine International Orange diamond core
            var dR = u * 0.12
            ctx.fillStyle = root.accentColor.toString()
            ctx.beginPath()
            ctx.moveTo(cx, cy - dR)
            ctx.lineTo(cx + dR * 0.86, cy)
            ctx.lineTo(cx, cy + dR * 1.15)
            ctx.lineTo(cx - dR * 0.86, cy)
            ctx.closePath()
            ctx.fill()
        }
    }
}
