pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import McuStudio

Rectangle {
    id: root
    property var series: []
    property bool normalized: true
    property bool compact: true
    property real hoverRatio: -1

    function toList(v) {
        if (!v) return []
        if (Array.isArray(v)) return v
        if (typeof v === "object" && v.length !== undefined) {
            var arr = []
            for (var i = 0; i < v.length; ++i) arr.push(v[i])
            return arr
        }
        return []
    }

    function fmtNum(v) {
        var n = Number(v)
        if (!isFinite(n)) return "-"
        if (Math.abs(n) >= 1000 || n === Math.round(n)) return String(Math.round(n * 100) / 100)
        return n.toFixed(2)
    }

    onSeriesChanged: scopeCanvas.requestPaint()
    onNormalizedChanged: scopeCanvas.requestPaint()
    onHoverRatioChanged: scopeCanvas.requestPaint()

    Connections {
        target: Theme
        function onIsDarkChanged() { scopeCanvas.requestPaint() }
    }

    implicitHeight: col.implicitHeight + Theme.s2 * 2
    radius: Theme.radiusMd
    color: Theme.codeBg
    border.color: Theme.borderSubtle
    border.width: 1

    readonly property var summaryRows: {
        var chs = root.toList(root.series)
        var out = []
        for (var i = 0; i < chs.length; ++i) {
            var ch = chs[i] || ({})
            var vals = root.toList(ch.values)
            var len = vals.length
            var idx = len > 0
                ? (root.hoverRatio >= 0
                    ? Math.max(0, Math.min(len - 1, Math.round(root.hoverRatio * (len - 1))))
                    : (len - 1))
                : -1
            var cur = idx >= 0 ? Number(vals[idx]) : NaN
            var mn = len > 0 ? Number(vals[0]) : NaN
            var mx = mn
            for (var k = 1; k < len; ++k) {
                var vv = Number(vals[k])
                if (vv < mn) mn = vv
                if (vv > mx) mx = vv
            }
            out.push({
                expr: String(ch.expr || ""),
                color: String(ch.color || "#06B6D4"),
                currentText: idx >= 0 ? root.fmtNum(cur) : "-",
                rangeText: len > 0 ? (root.fmtNum(mn) + ".." + root.fmtNum(mx)) : ""
            })
        }
        return out
    }

    ColumnLayout {
        id: col
        anchors.fill: parent
        anchors.margins: Theme.s2
        spacing: Theme.s2

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: root.compact ? 116 : 164

            Text {
                anchors.centerIn: parent
                visible: root.summaryRows.length === 0
                text: qsTr("Toggle channel dots on watch cards to plot live waveforms")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textXs
                color: Theme.textMuted
            }

            Canvas {
                id: scopeCanvas
                anchors.fill: parent
                visible: root.summaryRows.length > 0
                onWidthChanged: requestPaint()
                onHeightChanged: requestPaint()

                onPaint: {
                    if (width <= 0 || height <= 0) return
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)

                    var chs = root.toList(root.series)
                    if (!chs || chs.length === 0) return

                    var padX = 8
                    var padY = 10
                    var w = Math.max(10, width - padX * 2)
                    var h = Math.max(10, height - padY * 2)

                    // Graticule grid
                    ctx.strokeStyle = Theme.alpha(Theme.borderStrong, Theme.isDark ? 0.28 : 0.35).toString()
                    ctx.lineWidth = 0.8
                    for (var gy = 0; gy <= 4; ++gy) {
                        var yGrid = padY + (gy / 4) * h
                        ctx.beginPath()
                        ctx.moveTo(padX, yGrid)
                        ctx.lineTo(padX + w, yGrid)
                        ctx.stroke()
                    }
                    for (var gx = 0; gx <= 6; ++gx) {
                        var xGrid = padX + (gx / 6) * w
                        ctx.beginPath()
                        ctx.moveTo(xGrid, padY)
                        ctx.lineTo(xGrid, padY + h)
                        ctx.stroke()
                    }

                    // Global min/max for Absolute mode
                    var gMin = Infinity
                    var gMax = -Infinity
                    if (!root.normalized) {
                        for (var c0 = 0; c0 < chs.length; ++c0) {
                            var v0 = root.toList(chs[c0].values)
                            for (var p0 = 0; p0 < v0.length; ++p0) {
                                var val0 = Number(v0[p0])
                                if (isFinite(val0)) {
                                    if (val0 < gMin) gMin = val0
                                    if (val0 > gMax) gMax = val0
                                }
                            }
                        }
                    }

                    for (var ci = 0; ci < chs.length; ++ci) {
                        var ch = chs[ci] || ({})
                        var pts = root.toList(ch.values)
                        if (pts.length === 0) continue

                        var cMin = gMin
                        var cMax = gMax
                        if (root.normalized || !isFinite(cMin) || !isFinite(cMax)) {
                            cMin = Number(pts[0])
                            cMax = cMin
                            for (var pi = 1; pi < pts.length; ++pi) {
                                var pv = Number(pts[pi])
                                if (pv < cMin) cMin = pv
                                if (pv > cMax) cMax = pv
                            }
                        }
                        var span = cMax - cMin

                        var strokeHex = String(ch.color || "#06B6D4")
                        ctx.lineWidth = 1.9
                        ctx.lineJoin = "round"
                        ctx.strokeStyle = strokeHex
                        ctx.beginPath()

                        if (pts.length === 1) {
                            var midY = padY + h * 0.5
                            ctx.moveTo(padX, midY)
                            ctx.lineTo(padX + w, midY)
                        } else {
                            for (var j = 0; j < pts.length; ++j) {
                                var x = padX + (j / (pts.length - 1)) * w
                                var norm = span > 0 ? (Number(pts[j]) - cMin) / span : 0.5
                                var y = padY + h - norm * h
                                if (j === 0) ctx.moveTo(x, y)
                                else ctx.lineTo(x, y)
                            }
                        }
                        ctx.stroke()

                        // Highlight hovered or latest point
                        var hiIdx = root.hoverRatio >= 0
                            ? Math.max(0, Math.min(pts.length - 1, Math.round(root.hoverRatio * (pts.length - 1))))
                            : (pts.length - 1)
                        var hiX = pts.length <= 1 ? (padX + w) : (padX + (hiIdx / (pts.length - 1)) * w)
                        var hiNorm = span > 0 ? (Number(pts[hiIdx]) - cMin) / span : 0.5
                        var hiY = pts.length <= 1 ? (padY + h * 0.5) : (padY + h - hiNorm * h)
                        ctx.fillStyle = strokeHex
                        ctx.beginPath()
                        ctx.arc(hiX, hiY, 3.0, 0, Math.PI * 2)
                        ctx.fill()
                    }

                    // Crosshair vertical line on hover
                    if (root.hoverRatio >= 0) {
                        var cx = padX + root.hoverRatio * w
                        ctx.strokeStyle = Theme.alpha(Theme.textPrimary, 0.45).toString()
                        ctx.lineWidth = 1
                        ctx.beginPath()
                        ctx.moveTo(cx, padY)
                        ctx.lineTo(cx, padY + h)
                        ctx.stroke()
                    }
                }
            }

            HoverHandler {
                id: scopeHover
                onPointChanged: {
                    if (hovered && scopeCanvas.width > 16) {
                        var r = (point.position.x - 8) / (scopeCanvas.width - 16)
                        root.hoverRatio = Math.max(0, Math.min(1, r))
                    }
                }
                onHoveredChanged: {
                    if (!hovered) root.hoverRatio = -1
                }
            }
        }

        // Per-channel readout & range legend
        Flow {
            visible: root.summaryRows.length > 0
            Layout.fillWidth: true
            spacing: Theme.s2 + 4

            Repeater {
                model: root.summaryRows

                delegate: RowLayout {
                    id: legDel
                    required property var modelData
                    spacing: 5

                    Rectangle {
                        width: 8
                        height: 8
                        radius: 4
                        color: String(legDel.modelData.color)
                    }

                    Text {
                        text: String(legDel.modelData.expr)
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightMedium
                        color: Theme.textSecondary
                    }

                    Text {
                        text: String(legDel.modelData.currentText)
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.weight: Theme.weightSemiBold
                        color: String(legDel.modelData.color)
                    }

                    Text {
                        visible: !root.compact && String(legDel.modelData.rangeText).length > 0
                        text: "[" + String(legDel.modelData.rangeText) + "]"
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        color: Theme.textMuted
                    }
                }
            }
        }
    }
}
