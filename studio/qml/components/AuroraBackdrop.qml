import QtQuick
import McuStudio

Item {
    id: root
    property bool animated: true
    property real intensity: 1.0

    clip: true

    property real sweepPhase: 0.0

    NumberAnimation on sweepPhase {
        from: 0.0
        to: 360.0
        duration: 48000
        loops: Animation.Infinite
        running: root.animated && root.visible && Theme.animationsEnabled
    }

    onSweepPhaseChanged: if (root.animated && root.visible) gridCanvas.requestPaint()

    Connections {
        target: Theme
        function onIsDarkChanged() { gridCanvas.requestPaint() }
    }

    // Subtle Rhine Lab coordinate grid + crosshair registration marks + sweeping orbital arcs
    Canvas {
        id: gridCanvas
        anchors.fill: parent
        Component.onCompleted: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
            if (width <= 0 || height <= 0) return
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            var alphaScale = Math.max(0.2, Math.min(1.5, root.intensity))
            var spacing = 44

            // Coordinate micro-dots + every 4th intersection crosshair '+'
            ctx.fillStyle = Theme.alpha(Theme.borderStrong, (Theme.isDark ? 0.24 : 0.34) * alphaScale).toString()
            ctx.strokeStyle = Theme.alpha(Theme.accent, (Theme.isDark ? 0.24 : 0.28) * alphaScale).toString()
            ctx.lineWidth = 1

            for (var ix = 1; ix * spacing < width; ++ix) {
                var px = ix * spacing
                for (var iy = 1; iy * spacing < height; ++iy) {
                    var py = iy * spacing
                    if (ix % 4 === 0 && iy % 4 === 0) {
                        ctx.beginPath()
                        ctx.moveTo(px - 3.5, py)
                        ctx.lineTo(px + 3.5, py)
                        ctx.moveTo(px, py - 3.5)
                        ctx.lineTo(px, py + 3.5)
                        ctx.stroke()
                    } else {
                        ctx.fillRect(px - 0.7, py - 0.7, 1.4, 1.4)
                    }
                }
            }

            // Sweeping orbital telemetry arcs (top-right & bottom-left)
            var rot = (root.sweepPhase * Math.PI) / 180.0
            var rOuter = Math.min(width, height) * 0.44
            var cxTop = width * 0.86
            var cyTop = height * 0.16

            ctx.strokeStyle = Theme.alpha(Theme.accent, (Theme.isDark ? 0.14 : 0.12) * alphaScale).toString()
            ctx.lineWidth = 1.2
            ctx.beginPath()
            ctx.arc(cxTop, cyTop, rOuter, rot, rot + Math.PI * 1.1)
            ctx.stroke()

            ctx.strokeStyle = Theme.alpha(Theme.hueCyan, (Theme.isDark ? 0.13 : 0.11) * alphaScale).toString()
            ctx.beginPath()
            ctx.arc(cxTop, cyTop, rOuter * 0.72, -rot * 0.8, -rot * 0.8 + Math.PI * 0.85)
            ctx.stroke()

            // Corner blueprint brackets
            var m = 16
            var bl = 12
            ctx.strokeStyle = Theme.alpha(Theme.borderStrong, (Theme.isDark ? 0.38 : 0.45) * alphaScale).toString()
            ctx.lineWidth = 1.1
            ctx.beginPath()
            // Top-left
            ctx.moveTo(m, m + bl); ctx.lineTo(m, m); ctx.lineTo(m + bl, m)
            // Bottom-right
            ctx.moveTo(width - m - bl, height - m); ctx.lineTo(width - m, height - m); ctx.lineTo(width - m, height - m - bl)
            ctx.stroke()
        }
    }
}
