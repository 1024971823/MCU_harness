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
    signal toastRequested(string msg, string level)
    signal askAgentRequested(string prompt)

    property string activeTab: "csv" // "csv" | "sigrok"
    property string csvPathText: ""
    property real timeUnitS: 0.001
    property string sigrokProtocol: "spi"
    property bool sigrokUseDriver: false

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

    readonly property var repObj: Workbench.logicReport || ({})
    readonly property var csvRep: repObj.csv_report || null
    readonly property var channelItems: {
        var chans = csvRep && csvRep.channels ? csvRep.channels : null
        if (!chans) return []
        var out = []
        for (var k in chans) {
            if (Object.prototype.hasOwnProperty.call(chans, k)) {
                out.push(chans[k])
            }
        }
        return out
    }
    readonly property var annotationsList: toList(repObj.annotations)

    FileDialog {
        id: csvFileDlg
        title: qsTr("Open Digital Waveform CSV")
        nameFilters: [qsTr("CSV Waveform (*.csv)"), qsTr("All files (*)")]
        onAccepted: {
            root.csvPathText = Utils.urlToLocalFile(selectedFile)
            Workbench.analyzeLogicCsv(root.csvPathText, root.timeUnitS)
        }
    }

    FileDialog {
        id: srFileDlg
        title: qsTr("Open sigrok Capture (.sr)")
        nameFilters: [qsTr("sigrok Capture (*.sr *.vcd)"), qsTr("All files (*)")]
        onAccepted: {
            sigrokSourceField.text = Utils.urlToLocalFile(selectedFile)
        }
    }

    ScrollView {
        id: scroll
        anchors.fill: parent
        clip: true
        ScrollBar.vertical: AppScrollBar {}
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Item {
            width: scroll.availableWidth
            implicitHeight: mainCol.implicitHeight + Theme.s4 * 2

            ColumnLayout {
                id: mainCol
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: root.compact ? Theme.s3 : Theme.s5
                spacing: Theme.s3

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    IconChip {
                        visible: !root.compact
                        icon: Icons.activity
                        hue: Theme.huePink
                        size: 30
                        iconSize: 15
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Logic Analyzer & Protocols")
                            font.family: Theme.fontSans
                            font.pixelSize: root.compact ? Theme.textMd : Theme.textLg
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: !root.compact
                            Layout.fillWidth: true
                            text: qsTr("Zero-dependency digital CSV edge/duty metrics & sigrok SPI/I2C/UART/CAN protocol decoding")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textXs
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    Pill {
                        compact: true
                        hue: Theme.huePink
                        text: root.csvRep ? qsTr("%1 ch").arg(root.channelItems.length) : qsTr("Decoder")
                    }
                }

                TabBarLine {
                    Layout.fillWidth: true
                    currentId: root.activeTab
                    tabs: [
                        { id: "csv",    label: qsTr("CSV Waveform") },
                        { id: "sigrok", label: qsTr("Protocol Decode") }
                    ]
                    onTabSelected: function(val) { root.activeTab = val }
                }

                // CSV Waveform Analysis
                Rectangle {
                    visible: root.activeTab === "csv"
                    Layout.fillWidth: true
                    implicitHeight: csvCol.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.alpha(Theme.huePink, 0.28)
                    border.width: 1

                    ColumnLayout {
                        id: csvCol
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            AppTextField {
                                Layout.fillWidth: true
                                monospace: true
                                text: root.csvPathText
                                placeholderText: qsTr("captures/pwm.csv")
                                onTextEdited: root.csvPathText = text
                                onAccepted: {
                                    if (text.trim().length > 0) {
                                        Workbench.analyzeLogicCsv(text.trim(), root.timeUnitS)
                                    }
                                }
                            }

                            IconButton {
                                buttonSize: 30
                                iconSize: 14
                                iconName: Icons.folderOpen
                                tooltipText: qsTr("Browse CSV")
                                onClicked: csvFileDlg.open()
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Chip {
                                text: "1 s"
                                active: root.timeUnitS === 1.0
                                hue: Theme.huePink
                                onClicked: root.timeUnitS = 1.0
                            }
                            Chip {
                                text: "1 ms"
                                active: root.timeUnitS === 0.001
                                hue: Theme.huePink
                                onClicked: root.timeUnitS = 0.001
                            }
                            Chip {
                                text: "1 us"
                                active: root.timeUnitS === 0.000001
                                hue: Theme.huePink
                                onClicked: root.timeUnitS = 0.000001
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "primary"
                                iconName: Icons.activity
                                loading: Workbench.logicLoading
                                enabled: root.csvPathText.trim().length > 0
                                text: qsTr("Analyze")
                                onClicked: Workbench.analyzeLogicCsv(root.csvPathText.trim(), root.timeUnitS)
                            }

                            AppButton {
                                visible: root.channelItems.length > 0
                                buttonSize: "sm"
                                variant: "secondary"
                                iconName: Icons.sparkles
                                text: qsTr("Ask AI")
                                onClicked: {
                                    var lines = []
                                    for (var i = 0; i < root.channelItems.length; ++i) {
                                        var c = root.channelItems[i]
                                        lines.push(String(c.channel) + ": state=" + c.idle_state +
                                            ", freq=" + (c.frequency_hz || 0) + "Hz, duty=" +
                                            Number(c.duty_cycle_pct || 0).toFixed(1) + "%")
                                    }
                                    root.askAgentRequested(qsTr("Inspect these digital waveform metrics:\n") + lines.join("\n"))
                                }
                            }
                        }

                        Rectangle {
                            visible: root.csvRep !== null
                            Layout.fillWidth: true
                            implicitHeight: csvSumRow.implicitHeight + Theme.s2 * 2
                            radius: Theme.radiusMd
                            color: Theme.bgElevated
                            border.color: Theme.border
                            border.width: 1

                            RowLayout {
                                id: csvSumRow
                                anchors.fill: parent
                                anchors.margins: Theme.s2
                                spacing: Theme.s3

                                Text {
                                    text: root.csvRep
                                        ? qsTr("%1 samples · %2 s")
                                            .arg(root.csvRep.sample_count || 0)
                                            .arg(Number(root.csvRep.duration_s || 0).toPrecision(4))
                                        : ""
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textSecondary
                                }
                                Item { Layout.fillWidth: true }
                            }
                        }

                        EmptyState {
                            Layout.fillWidth: true
                            visible: root.channelItems.length === 0
                            iconName: Icons.activity
                            title: root.repObj.error ? String(root.repObj.error) : qsTr("No digital capture loaded")
                            description: qsTr("Select a multi-channel CSV capture to inspect frequency, duty cycle, and rising/falling edges.")
                        }

                        Repeater {
                            model: root.channelItems
                            delegate: Rectangle {
                                id: chCard
                                required property var modelData
                                readonly property real duty: Math.max(0, Math.min(100, Number(modelData.duty_cycle_pct || 0)))
                                readonly property string idleSt: String(modelData.idle_state || "LOW")

                                Layout.fillWidth: true
                                implicitHeight: chCol.implicitHeight + Theme.s2 * 2
                                radius: Theme.radiusMd
                                color: Theme.bgElevated
                                border.color: Theme.border
                                border.width: 1

                                ColumnLayout {
                                    id: chCol
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    spacing: 4

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.s2

                                        Text {
                                            text: String(chCard.modelData.channel || "")
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textSm
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.textPrimary
                                        }

                                        Badge {
                                            compact: true
                                            text: chCard.idleSt
                                            variant: chCard.idleSt === "TOGGLING" ? "accent" : (chCard.idleSt === "HIGH" ? "success" : "neutral")
                                        }

                                        Item { Layout.fillWidth: true }

                                        Text {
                                            text: chCard.modelData.frequency_hz
                                                ? (Number(chCard.modelData.frequency_hz).toFixed(1) + " Hz")
                                                : "DC"
                                            font.family: Theme.fontMono
                                            font.pixelSize: Theme.textXs
                                            font.weight: Theme.weightSemiBold
                                            color: Theme.huePink
                                        }
                                    }

                                    AppProgressBar {
                                        Layout.fillWidth: true
                                        barHeight: 5
                                        fillColor: Theme.huePink
                                        from: 0
                                        to: 100
                                        value: chCard.duty
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Duty %1% · ↑%2 ↓%3")
                                            .arg(chCard.duty.toFixed(1))
                                            .arg(chCard.modelData.rising_edges || 0)
                                            .arg(chCard.modelData.falling_edges || 0)
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        color: Theme.textMuted
                                    }
                                }
                            }
                        }
                    }
                }

                // sigrok Protocol Decode
                Rectangle {
                    visible: root.activeTab === "sigrok"
                    Layout.fillWidth: true
                    implicitHeight: srCol.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.alpha(Theme.hueCyan, 0.28)
                    border.width: 1

                    ColumnLayout {
                        id: srCol
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            Chip {
                                text: qsTr(".sr File")
                                active: !root.sigrokUseDriver
                                hue: Theme.hueCyan
                                onClicked: root.sigrokUseDriver = false
                            }
                            Chip {
                                text: qsTr("USB Driver")
                                active: root.sigrokUseDriver
                                hue: Theme.hueCyan
                                onClicked: root.sigrokUseDriver = true
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            AppTextField {
                                id: sigrokSourceField
                                Layout.fillWidth: true
                                monospace: true
                                placeholderText: root.sigrokUseDriver ? "fx2lafw" : qsTr("captures/spi.sr")
                                text: root.sigrokUseDriver ? "fx2lafw" : ""
                            }

                            IconButton {
                                visible: !root.sigrokUseDriver
                                buttonSize: 30
                                iconSize: 14
                                iconName: Icons.folderOpen
                                tooltipText: qsTr("Browse .sr capture")
                                onClicked: srFileDlg.open()
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.s1 + 2

                            Repeater {
                                model: ["spi", "i2c", "uart", "pwm", "can"]
                                delegate: Chip {
                                    id: protoChip
                                    required property string modelData
                                    text: modelData.toUpperCase()
                                    active: root.sigrokProtocol === modelData
                                    hue: Theme.hueCyan
                                    onClicked: root.sigrokProtocol = protoChip.modelData
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            AppTextField {
                                id: channelsField
                                Layout.fillWidth: true
                                monospace: true
                                placeholderText: qsTr("Channels (e.g. D0,D1,D2)")
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "primary"
                                iconName: Icons.play
                                loading: Workbench.logicLoading
                                enabled: sigrokSourceField.text.trim().length > 0
                                text: qsTr("Decode")
                                onClicked: Workbench.decodeLogicSigrok(
                                    sigrokSourceField.text.trim(),
                                    root.sigrokUseDriver,
                                    root.sigrokProtocol,
                                    channelsField.text.trim(),
                                    "4m"
                                )
                            }
                        }

                        EmptyState {
                            Layout.fillWidth: true
                            visible: root.annotationsList.length === 0
                            iconName: Icons.activity
                            title: root.repObj.error ? String(root.repObj.error) : qsTr("No protocol frames decoded")
                            description: qsTr("Requires sigrok-cli for .sr files or live USB logic analyzers (e.g. fx2lafw).")
                        }

                        Repeater {
                            model: root.annotationsList
                            delegate: Rectangle {
                                id: annRow
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: annTxt.implicitHeight + Theme.s1 * 2 + 4
                                radius: Theme.radiusMd
                                color: Theme.bgElevated
                                border.color: Theme.border
                                border.width: 1

                                Text {
                                    id: annTxt
                                    anchors.fill: parent
                                    anchors.margins: Theme.s2
                                    text: String(annRow.modelData.decoder || "") + ": " + String(annRow.modelData.annotation || annRow.modelData.raw_line || "")
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textPrimary
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
