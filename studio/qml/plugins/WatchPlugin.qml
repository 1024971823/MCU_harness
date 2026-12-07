pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtQuick.Layouts
import McuStudio
import "../components"

Item {
    id: root
    property bool compact: width < 560
    property bool showScope: true
    property bool scopeNormalized: true
    property string writeExpr: ""
    property string writeTypeName: ""
    property string writeAddrHex: ""
    property string writeCurDisplay: ""

    signal toastRequested(string msg, string level)

    readonly property var scopeSeries: {
        var rev = Workbench.watchModel ? Workbench.watchModel.revision : 0
        void(rev)
        return Workbench.watchModel ? Workbench.watchModel.plotSeries() : []
    }

    readonly property var suggestions: {
        var arr = Workbench.watchSuggestions
        if (!arr) return []
        if (Array.isArray(arr)) return arr
        if (typeof arr === "object" && arr.length !== undefined) {
            var out = []
            for (var i = 0; i < arr.length; ++i) out.push(arr[i])
            return out
        }
        return []
    }

    function submitWatch() {
        var expr = exprField.text.trim()
        if (expr.length === 0) return
        Workbench.addWatch(expr)
        exprField.text = ""
        Workbench.clearWatchSuggestions()
        root.toastRequested(qsTr("Added watch: %1").arg(expr), "info")
    }

    function applySuggestion(item) {
        if (!item) return
        var ex = String(item.expr || "")
        var k = String(item.kind || "")
        if (k === "struct" || k === "union") {
            exprField.text = ex + "."
            exprField.inputField.forceActiveFocus()
            Workbench.searchWatchSymbols(exprField.text)
        } else {
            Workbench.addWatch(ex)
            exprField.text = ""
            Workbench.clearWatchSuggestions()
            root.toastRequested(qsTr("Added watch: %1").arg(ex), "info")
        }
    }

    function openWriteDialog(expr, typeName, addrHex, curDisplay) {
        root.writeExpr = expr
        root.writeTypeName = typeName
        root.writeAddrHex = addrHex
        root.writeCurDisplay = curDisplay
        writeValueField.text = curDisplay
        confirmWriteDlg.open()
        writeValueField.inputField.forceActiveFocus()
    }

    Timer {
        id: searchDebounce
        interval: 180
        repeat: false
        onTriggered: {
            var q = exprField.text.trim()
            if (q.length > 0) {
                Workbench.searchWatchSymbols(q)
            } else {
                Workbench.clearWatchSuggestions()
            }
        }
    }

    Connections {
        target: Workbench
        function onWatchWriteFinished(expr, ok, message) {
            root.toastRequested(message, ok ? "success" : "error")
        }
    }

    FileDialog {
        id: csvSaveDlg
        title: qsTr("Export Watch Waveforms to CSV")
        fileMode: FileDialog.SaveFile
        nameFilters: [qsTr("CSV files (*.csv)"), qsTr("All files (*)")]
        defaultSuffix: "csv"
        onAccepted: {
            var ok = Workbench.watchModel.exportCsv(selectedFile)
            root.toastRequested(
                ok ? qsTr("Exported waveforms to %1").arg(Utils.basename(selectedFile))
                   : qsTr("Failed to export CSV (no numeric samples)"),
                ok ? "success" : "error"
            )
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: root.compact ? Theme.s3 : Theme.s5
        spacing: Theme.s3

        // Header
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2 + 2

            IconChip {
                visible: !root.compact
                icon: Icons.variable
                hue: Theme.hueCyan
                size: 32
                iconSize: 16
            }

            ColumnLayout {
                visible: !root.compact
                Layout.fillWidth: true
                spacing: 1

                Text {
                    Layout.fillWidth: true
                    text: qsTr("DWARF Live Watch")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textLg
                    font.weight: Theme.weightSemiBold
                    color: Theme.textPrimary
                    elide: Text.ElideRight
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Non-intrusive RAM symbol sampling, safe write & oscilloscope")
                    font.family: Theme.fontSans
                    font.pixelSize: Theme.textXs
                    color: Theme.textSecondary
                    elide: Text.ElideRight
                }
            }

            Text {
                visible: root.compact
                Layout.fillWidth: true
                text: qsTr("DWARF Live Watch & Scope")
                font.family: Theme.fontSans
                font.pixelSize: Theme.textXs
                color: Theme.textSecondary
                elide: Text.ElideRight
            }

            Pill {
                hue: Theme.hueCyan
                text: qsTr("%1 symbols").arg(watchRep.count)
                compact: root.compact
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.activity
                active: root.showScope
                tooltipText: root.showScope ? qsTr("Hide Oscilloscope") : qsTr("Show Oscilloscope")
                onClicked: root.showScope = !root.showScope
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.download
                enabled: watchRep.count > 0
                tooltipText: qsTr("Export CSV")
                onClicked: csvSaveDlg.open()
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.refresh
                tooltipText: qsTr("Refresh Watch Values")
                onClicked: {
                    Workbench.refreshSnapshot()
                    root.toastRequested(qsTr("Watch values refreshed"), "info")
                }
            }

            IconButton {
                buttonSize: 28
                iconSize: 14
                iconName: Icons.trash
                danger: true
                enabled: watchRep.count > 0
                tooltipText: qsTr("Clear All Watches")
                onClicked: {
                    Workbench.clearWatch()
                    root.toastRequested(qsTr("Cleared all watches"), "info")
                }
            }
        }

        // Add Expression Bar
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2

            AppTextField {
                id: exprField
                Layout.fillWidth: true
                monospace: true
                leadingIcon: Icons.plus
                placeholderText: root.compact
                    ? qsTr("Search ELF symbol or expression...")
                    : qsTr("Search ELF symbols or enter C expression (e.g. g_ticks, motor.iq)...")
                clearable: true
                onTextEdited: searchDebounce.restart()
                onAccepted: root.submitWatch()
            }

            AppButton {
                variant: "primary"
                iconName: Icons.plus
                text: root.compact ? qsTr("Add") : qsTr("Add Watch")
                enabled: exprField.text.trim().length > 0
                onClicked: root.submitWatch()
            }
        }

        // ELF Symbol Autocomplete Suggestions Card (only visible while typing matches)
        Rectangle {
            visible: root.suggestions.length > 0
            Layout.fillWidth: true
            implicitHeight: Math.min(200, sugCol.implicitHeight + Theme.s2 * 2)
            radius: Theme.radiusMd + 2
            color: Theme.bgSurface
            border.color: Theme.alpha(Theme.hueCyan, 0.45)
            border.width: 1
            clip: true

            ScrollView {
                anchors.fill: parent
                anchors.margins: Theme.s2
                contentWidth: availableWidth
                ScrollBar.vertical: AppScrollBar {}

                ColumnLayout {
                    id: sugCol
                    width: parent.width
                    spacing: 2

                    Repeater {
                        model: root.suggestions

                        delegate: Rectangle {
                            id: sugRow
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: sugInner.implicitHeight + Theme.s1 * 2 + 2
                            radius: Theme.radiusSm + 2
                            color: sugHover.hovered ? Theme.bgHover : "transparent"

                            HoverHandler { id: sugHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: root.applySuggestion(sugRow.modelData) }

                            RowLayout {
                                id: sugInner
                                anchors.fill: parent
                                anchors.leftMargin: Theme.s2
                                anchors.rightMargin: Theme.s2
                                anchors.topMargin: Theme.s1
                                anchors.bottomMargin: Theme.s1
                                spacing: Theme.s2

                                Text {
                                    Layout.fillWidth: true
                                    text: String(sugRow.modelData.expr || "")
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    font.weight: Theme.weightMedium
                                    color: Theme.textPrimary
                                    elide: Text.ElideMiddle
                                }

                                Badge {
                                    visible: !!(sugRow.modelData.type_name)
                                    text: String(sugRow.modelData.type_name || "")
                                    variant: "info"
                                    compact: true
                                }

                                Text {
                                    visible: !root.compact && !!(sugRow.modelData.address_hex)
                                    text: String(sugRow.modelData.address_hex || "")
                                    font.family: Theme.fontMono
                                    font.pixelSize: 10
                                    color: Theme.textMuted
                                }
                            }
                        }
                    }
                }
            }
        }

        // Multi-Channel Live Oscilloscope Card
        Rectangle {
            visible: root.showScope && watchRep.count > 0
            Layout.fillWidth: true
            implicitHeight: scopeCol.implicitHeight + Theme.s3 * 2
            radius: Theme.radiusLg
            color: Theme.bgSurface
            border.color: Theme.borderSubtle
            border.width: 1

            ColumnLayout {
                id: scopeCol
                anchors.fill: parent
                anchors.margins: Theme.s3
                spacing: Theme.s2

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    Icon { name: Icons.activity; size: 14; color: Theme.hueCyan }

                    Text {
                        text: qsTr("Multi-Channel Scope")
                        font.family: Theme.fontSans
                        font.pixelSize: Theme.textSm
                        font.weight: Theme.weightSemiBold
                        color: Theme.textPrimary
                        Layout.fillWidth: true
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: "ghost"
                        text: root.scopeNormalized ? qsTr("Norm Y") : qsTr("Shared Y")
                        onClicked: root.scopeNormalized = !root.scopeNormalized
                    }

                    AppButton {
                        buttonSize: "sm"
                        variant: "secondary"
                        iconName: Workbench.watchModel.plotPaused ? Icons.play : Icons.pause
                        text: Workbench.watchModel.plotPaused ? qsTr("Resume") : qsTr("Pause")
                        onClicked: Workbench.watchModel.plotPaused = !Workbench.watchModel.plotPaused
                    }
                }

                LiveWaveformCanvas {
                    Layout.fillWidth: true
                    series: root.scopeSeries
                    normalized: root.scopeNormalized
                    compact: root.compact
                }
            }
        }

        // Watch Cards Container (1-col in compact panel, 2-col grid when maximized)
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            EmptyState {
                visible: watchRep.count === 0
                anchors.fill: parent
                iconName: Icons.variable
                title: qsTr("No Watch Expressions")
                description: qsTr("Search an ELF symbol or enter a C struct field above to monitor, plot, or safely tune live target variables.")
            }

            ScrollView {
                id: watchScroll
                visible: watchRep.count > 0
                anchors.fill: parent
                clip: true
                ScrollBar.vertical: AppScrollBar {}
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                Item {
                    width: watchScroll.availableWidth
                    implicitHeight: watchGrid.implicitHeight + Theme.s2

                    GridLayout {
                        id: watchGrid
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        columns: root.compact ? 1 : 2
                        columnSpacing: Theme.s3
                        rowSpacing: Theme.s3

                        Repeater {
                            id: watchRep
                            model: Workbench.watchModel

                            delegate: Rectangle {
                                id: watchCard
                                required property int index
                                required property string expr
                                required property string addressHex
                                required property string typeName
                                required property string kind
                                required property string display
                                required property string hex
                                required property string error
                                required property bool changed
                                required property int changeSerial
                                required property var history
                                required property bool plotEnabled
                                required property string seriesColor
                                required property bool writable

                                readonly property bool hasError: error && error.length > 0
                                property bool showDetails: false
                                readonly property var samples: {
                                    if (history && history.length > 0) return history
                                    var v = parseFloat(display)
                                    return (!hasError && !isNaN(v) && isFinite(v)) ? [v] : []
                                }
                                readonly property color chColor: (seriesColor && seriesColor.length > 0) ? seriesColor : Theme.hueCyan

                                Component.onCompleted: sparkCanvas.requestPaint()
                                onHistoryChanged: sparkCanvas.requestPaint()
                                onDisplayChanged: sparkCanvas.requestPaint()
                                onWidthChanged: sparkCanvas.requestPaint()
                                onChangeSerialChanged: {
                                    if (changeSerial > 0) {
                                        sparkCanvas.requestPaint()
                                        if (Theme.animationsEnabled) {
                                            flashAnim.restart()
                                        }
                                    }
                                }

                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                Layout.alignment: Qt.AlignTop
                                implicitHeight: cardCol.implicitHeight + Theme.s3 * 2
                                radius: Theme.radiusLg
                                color: hasError
                                    ? Theme.warningSubtle
                                    : (changed ? Theme.alpha(chColor, Theme.isDark ? 0.08 : 0.06) : Theme.bgSurface)
                                border.color: hasError
                                    ? Theme.alpha(Theme.warning, 0.45)
                                    : (changed ? Theme.alpha(chColor, 0.55) : (cardHover.hovered ? Theme.borderStrong : Theme.borderSubtle))
                                border.width: 1

                                Behavior on border.color {
                                    ColorAnimation { duration: Theme.animationsEnabled ? Theme.animFast : 0 }
                                }
                                HoverHandler { id: cardHover }

                                Rectangle {
                                    id: flashRect
                                    anchors.fill: parent
                                    radius: parent.radius
                                    color: Theme.alpha(watchCard.chColor, 0.18)
                                    opacity: 0.0
                                }

                                SequentialAnimation {
                                    id: flashAnim
                                    NumberAnimation { target: flashRect; property: "opacity"; from: 0.0; to: 1.0; duration: 90 }
                                    NumberAnimation { target: flashRect; property: "opacity"; from: 1.0; to: 0.0; duration: 510; easing.type: Easing.OutCubic }
                                }

                                ColumnLayout {
                                    id: cardCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s3
                                    spacing: Theme.s2

                                    // Top Row
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        // Clickable Plot Channel Toggle Dot
                                        Rectangle {
                                            width: 12
                                            height: 12
                                            radius: 6
                                            color: watchCard.plotEnabled ? watchCard.chColor : "transparent"
                                            border.color: watchCard.hasError ? Theme.warning : watchCard.chColor
                                            border.width: 1.8

                                            HoverHandler { id: chHover; cursorShape: Qt.PointingHandCursor }
                                            TapHandler {
                                                onTapped: Workbench.watchModel.setPlotEnabled(watchCard.expr, !watchCard.plotEnabled)
                                            }
                                            AppToolTip {
                                                visible: chHover.hovered
                                                text: watchCard.plotEnabled ? qsTr("Hide from oscilloscope") : qsTr("Show on oscilloscope")
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: watchCard.expr
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textBase
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                        }

                                        Badge {
                                            visible: (watchCard.typeName || "").length > 0
                                            text: watchCard.typeName || ""
                                            variant: "info"
                                            compact: true
                                        }

                                        Badge {
                                            visible: watchCard.changed && !watchCard.hasError
                                            text: qsTr("DELTA")
                                            variant: "accent"
                                            compact: true
                                        }

                                        IconButton {
                                            visible: watchCard.writable
                                            buttonSize: 24
                                            iconSize: 13
                                            iconName: Icons.squarePen
                                            tooltipText: qsTr("Write new value to target RAM")
                                            onClicked: root.openWriteDialog(
                                                watchCard.expr,
                                                watchCard.typeName,
                                                watchCard.addressHex,
                                                watchCard.display
                                            )
                                        }

                                        IconButton {
                                            buttonSize: 24
                                            iconSize: 13
                                            iconName: Icons.fileCode
                                            active: watchCard.showDetails
                                            tooltipText: qsTr("Toggle type & JSON details")
                                            onClicked: watchCard.showDetails = !watchCard.showDetails
                                        }

                                        IconButton {
                                            buttonSize: 24
                                            iconSize: 13
                                            iconName: Icons.copy
                                            tooltipText: qsTr("Copy value")
                                            onClicked: {
                                                Utils.copyToClipboard(watchCard.hasError ? watchCard.error : watchCard.display)
                                                root.toastRequested(qsTr("Copied %1").arg(watchCard.expr), "info")
                                            }
                                        }

                                        IconButton {
                                            buttonSize: 24
                                            iconSize: 13
                                            iconName: Icons.trash
                                            danger: true
                                            tooltipText: qsTr("Remove watch")
                                            onClicked: Workbench.removeWatch(watchCard.expr)
                                        }
                                    }

                                    // Value + Mini Sparkline Row
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s3

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 2

                                            Text {
                                                Layout.fillWidth: true
                                                text: watchCard.hasError ? watchCard.error : watchCard.display
                                                font.family: watchCard.hasError ? Theme.fontSans : Theme.fontMono
                                                font.pixelSize: root.compact ? Theme.textMd : Theme.textLg
                                                font.weight: Theme.weightSemiBold
                                                color: watchCard.hasError ? Theme.warning : watchCard.chColor
                                                elide: Text.ElideRight
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.s3

                                                Text {
                                                    visible: (watchCard.hex || "").length > 0
                                                    text: watchCard.hex || ""
                                                    font.family: Theme.fontMono
                                                    font.pixelSize: Theme.textXs
                                                    color: Theme.textSecondary
                                                }

                                                Text {
                                                    visible: (watchCard.addressHex || "").length > 0
                                                    text: "@ " + (watchCard.addressHex || "")
                                                    font.family: Theme.fontMono
                                                    font.pixelSize: Theme.textXs
                                                    color: Theme.textMuted
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }

                                        Rectangle {
                                            visible: !watchCard.hasError && watchCard.samples.length > 0
                                            Layout.preferredWidth: root.compact ? 112 : 186
                                            Layout.preferredHeight: 50
                                            radius: Theme.radiusMd
                                            color: Theme.codeBg
                                            border.color: Theme.borderSubtle
                                            border.width: 1

                                            Canvas {
                                                id: sparkCanvas
                                                anchors.fill: parent
                                                anchors.margins: 2
                                                Component.onCompleted: requestPaint()
                                                onWidthChanged: requestPaint()
                                                onHeightChanged: requestPaint()

                                                onPaint: {
                                                    if (width <= 0 || height <= 0) return
                                                    var ctx = getContext("2d")
                                                    ctx.clearRect(0, 0, width, height)
                                                    var pts = watchCard.samples
                                                    if (!pts || pts.length === 0) return

                                                    var padX = 5
                                                    var padY = 6
                                                    var w = width - padX * 2
                                                    var h = height - padY * 2

                                                    ctx.strokeStyle = Theme.alpha(Theme.borderStrong, Theme.isDark ? 0.25 : 0.35).toString()
                                                    ctx.lineWidth = 0.8
                                                    for (var gy = 0; gy <= 2; ++gy) {
                                                        var ly = padY + (gy / 2) * h
                                                        ctx.beginPath()
                                                        ctx.moveTo(padX, ly)
                                                        ctx.lineTo(padX + w, ly)
                                                        ctx.stroke()
                                                    }

                                                    var minV = pts[0]
                                                    var maxV = pts[0]
                                                    for (var i = 1; i < pts.length; ++i) {
                                                        if (pts[i] < minV) minV = pts[i]
                                                        if (pts[i] > maxV) maxV = pts[i]
                                                    }
                                                    var span = maxV - minV

                                                    if (pts.length > 1) {
                                                        ctx.fillStyle = Theme.alpha(watchCard.chColor, 0.16).toString()
                                                        ctx.beginPath()
                                                        ctx.moveTo(padX, padY + h)
                                                        for (var f = 0; f < pts.length; ++f) {
                                                            var fx = padX + (f / (pts.length - 1)) * w
                                                            var fnorm = span > 0 ? (pts[f] - minV) / span : 0.5
                                                            var fy = padY + h - fnorm * h
                                                            ctx.lineTo(fx, fy)
                                                        }
                                                        ctx.lineTo(padX + w, padY + h)
                                                        ctx.closePath()
                                                        ctx.fill()
                                                    }

                                                    ctx.lineWidth = 1.8
                                                    ctx.lineJoin = "round"
                                                    ctx.strokeStyle = watchCard.chColor.toString()
                                                    ctx.beginPath()
                                                    if (pts.length === 1) {
                                                        var midY = padY + h / 2
                                                        ctx.moveTo(padX, midY)
                                                        ctx.lineTo(padX + w, midY)
                                                    } else {
                                                        for (var j = 0; j < pts.length; ++j) {
                                                            var px = padX + (j / (pts.length - 1)) * w
                                                            var norm = span > 0 ? (pts[j] - minV) / span : 0.5
                                                            var py = padY + h - norm * h
                                                            if (j === 0) ctx.moveTo(px, py)
                                                            else ctx.lineTo(px, py)
                                                        }
                                                    }
                                                    ctx.stroke()

                                                    var lastNorm = span > 0 ? (pts[pts.length - 1] - minV) / span : 0.5
                                                    var lastY = pts.length === 1 ? (padY + h / 2) : (padY + h - lastNorm * h)
                                                    ctx.fillStyle = Theme.accent.toString()
                                                    ctx.beginPath()
                                                    ctx.arc(padX + w, lastY, 2.6, 0, Math.PI * 2)
                                                    ctx.fill()
                                                }
                                            }
                                        }
                                    }

                                    // Expandable Raw JSON / Type Details
                                    JsonView {
                                        visible: watchCard.showDetails
                                        Layout.fillWidth: true
                                        maxHeight: 160
                                        jsonValue: ({
                                            expr: watchCard.expr,
                                            type: watchCard.typeName || "",
                                            kind: watchCard.kind || "",
                                            address: watchCard.addressHex || "",
                                            value: watchCard.display || "",
                                            hex: watchCard.hex || "",
                                            changed: watchCard.changed,
                                            error: watchCard.error || ""
                                        })
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // HITL Safe Variable Write Confirmation Dialog
    AppDialog {
        id: confirmWriteDlg
        dialogWidth: 460
        iconName: Icons.squarePen
        iconColor: Theme.hueCyan
        stripColor: Theme.hueCyan
        title: qsTr("Write Target Variable")
        subtitle: qsTr("Live RAM write is safety-checked and audited")

        KeyValueRow {
            Layout.fillWidth: true
            label: qsTr("Symbol")
            value: root.writeExpr
            monospace: true
        }
        KeyValueRow {
            Layout.fillWidth: true
            label: qsTr("Type / Addr")
            value: root.writeTypeName + (root.writeAddrHex ? (" @ " + root.writeAddrHex) : "")
            monospace: true
        }
        KeyValueRow {
            Layout.fillWidth: true
            label: qsTr("Current Value")
            value: root.writeCurDisplay
            monospace: true
        }

        AppTextField {
            id: writeValueField
            Layout.fillWidth: true
            monospace: true
            placeholderText: qsTr("Enter new scalar value (decimal, 0x..., true/false)...")
            onAccepted: {
                if ((Workbench.interlockMode || "interactive") !== "read_only" && writeValueField.text.trim().length > 0) {
                    Workbench.writeWatchValue(root.writeExpr, writeValueField.text)
                    confirmWriteDlg.close()
                }
            }
        }

        Text {
            visible: (Workbench.interlockMode || "interactive") === "read_only"
            Layout.fillWidth: true
            text: qsTr("Memory writes are blocked while Safety Interlock is in Read-Only mode.")
            font.family: Theme.fontSans
            font.pixelSize: Theme.textXs
            color: Theme.hueRose
            wrapMode: Text.WordWrap
        }

        footer: [
            Item { Layout.fillWidth: true },
            AppButton {
                variant: "ghost"
                text: qsTr("Cancel")
                onClicked: confirmWriteDlg.close()
            },
            GradientButton {
                buttonSize: "sm"
                iconName: Icons.squarePen
                loading: Workbench.watchWriting
                enabled: !Workbench.watchWriting
                    && (Workbench.interlockMode || "interactive") !== "read_only"
                    && writeValueField.text.trim().length > 0
                text: Workbench.watchWriting ? qsTr("Writing…") : qsTr("Write RAM")
                onClicked: {
                    Workbench.writeWatchValue(root.writeExpr, writeValueField.text)
                    confirmWriteDlg.close()
                }
            }
        ]
    }
}
