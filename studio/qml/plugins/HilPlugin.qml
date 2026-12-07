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

    property string selectedSpecPath: ""
    property bool confirmedHwWrite: false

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

    readonly property var suitesList: toList(Workbench.hilSuites)
    readonly property var repObj: Workbench.hilReport || ({})
    readonly property var testCasesList: toList(repObj.tests)
    readonly property bool isReadOnlyMode: Workbench.interlockMode === "read_only"

    onSuitesListChanged: {
        if (selectedSpecPath.length === 0 && suitesList.length > 0) {
            selectedSpecPath = String(suitesList[0].path || "")
        }
    }

    FileDialog {
        id: hilFileDlg
        title: qsTr("Select HIL Regression Suite (.toml / .json)")
        nameFilters: [qsTr("HIL Suites (*.toml *.json)"), qsTr("All files (*)")]
        onAccepted: {
            root.selectedSpecPath = Utils.urlToLocalFile(selectedFile)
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

                // Header
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2

                    IconChip {
                        visible: !root.compact
                        icon: Icons.flaskConical
                        hue: Theme.hueLime
                        size: 30
                        iconSize: 15
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("HIL Test Runner")
                            font.family: Theme.fontSans
                            font.pixelSize: root.compact ? Theme.textMd : Theme.textLg
                            font.weight: Theme.weightSemiBold
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: !root.compact
                            Layout.fillWidth: true
                            text: qsTr("Hardware-in-the-loop automated assertions with mandatory Safe-Off teardown")
                            font.family: Theme.fontSans
                            font.pixelSize: Theme.textXs
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }

                    Badge {
                        visible: root.repObj.total_tests !== undefined
                        compact: true
                        text: root.repObj.passed ? qsTr("PASS") : qsTr("FAIL")
                        variant: root.repObj.passed ? "success" : "danger"
                    }
                }

                // Runner Controls Card
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: ctrlCol.implicitHeight + Theme.s3 * 2
                    radius: Theme.radiusLg + 2
                    color: Theme.bgSurface
                    border.color: Theme.alpha(Theme.hueLime, 0.30)
                    border.width: 1

                    ColumnLayout {
                        id: ctrlCol
                        anchors.fill: parent
                        anchors.margins: Theme.s3
                        spacing: Theme.s3

                        // Discovered suite pills
                        Flow {
                            visible: root.suitesList.length > 0
                            Layout.fillWidth: true
                            spacing: Theme.s1 + 2

                            Repeater {
                                model: root.suitesList
                                delegate: Chip {
                                    id: sChip
                                    required property var modelData
                                    readonly property string spath: String(modelData.path || "")
                                    text: String(modelData.name || spath)
                                    active: root.selectedSpecPath === spath
                                    hue: Theme.hueLime
                                    onClicked: root.selectedSpecPath = spath
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            AppTextField {
                                Layout.fillWidth: true
                                monospace: true
                                text: root.selectedSpecPath
                                placeholderText: qsTr("hil/smoke.hil.toml")
                                onTextEdited: root.selectedSpecPath = text
                            }

                            IconButton {
                                buttonSize: 30
                                iconSize: 14
                                iconName: Icons.folderOpen
                                tooltipText: qsTr("Browse suite file")
                                onClicked: hilFileDlg.open()
                            }

                            IconButton {
                                buttonSize: 30
                                iconSize: 14
                                iconName: Icons.refresh
                                tooltipText: qsTr("Rescan project HIL suites")
                                onClicked: Workbench.listHilSuites()
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s2

                            AppSwitch {
                                checked: root.confirmedHwWrite && !root.isReadOnlyMode
                                enabled: !root.isReadOnlyMode
                                onToggled: root.confirmedHwWrite = checked
                            }

                            Text {
                                Layout.fillWidth: true
                                text: root.isReadOnlyMode
                                    ? qsTr("HW writes blocked in Read-only mode")
                                    : qsTr("Confirm active HW writes during suite")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textXs
                                color: root.isReadOnlyMode ? Theme.hueAmber : Theme.textSecondary
                                wrapMode: Text.WordWrap
                            }

                            AppButton {
                                buttonSize: "sm"
                                variant: "primary"
                                iconName: Icons.play
                                loading: Workbench.hilLoading
                                enabled: root.selectedSpecPath.trim().length > 0
                                text: qsTr("Run Suite")
                                onClicked: Workbench.runHilSuite(root.selectedSpecPath.trim(), root.confirmedHwWrite && !root.isReadOnlyMode)
                            }
                        }
                    }
                }

                // Suite Summary Banner
                Rectangle {
                    visible: root.repObj.total_tests !== undefined || !!(root.repObj.error)
                    Layout.fillWidth: true
                    implicitHeight: sumRow.implicitHeight + Theme.s2 * 2 + 4
                    radius: Theme.radiusLg
                    color: root.repObj.passed ? Theme.successSubtle : Theme.dangerSubtle
                    border.color: Theme.alpha(root.repObj.passed ? Theme.hueEmerald : Theme.hueRose, 0.45)
                    border.width: 1

                    RowLayout {
                        id: sumRow
                        anchors.fill: parent
                        anchors.margins: Theme.s2 + 2
                        spacing: Theme.s2

                        Icon {
                            name: root.repObj.passed ? Icons.circleCheck : Icons.circleX
                            size: 16
                            color: root.repObj.passed ? Theme.hueEmerald : Theme.hueRose
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                Layout.fillWidth: true
                                text: root.repObj.name
                                    ? qsTr("%1 · %2/%3 passed (%4 ms)")
                                        .arg(String(root.repObj.name))
                                        .arg(root.repObj.passed_tests || 0)
                                        .arg(root.repObj.total_tests || 0)
                                        .arg(Number(root.repObj.duration_ms || 0).toFixed(1))
                                    : String(root.repObj.error || "")
                                font.family: Theme.fontSans
                                font.pixelSize: Theme.textSm
                                font.weight: Theme.weightSemiBold
                                color: Theme.textPrimary
                                wrapMode: Text.WordWrap
                            }

                            Text {
                                visible: !!(root.repObj.error) && !!(root.repObj.name)
                                Layout.fillWidth: true
                                text: String(root.repObj.error || "")
                                font.family: Theme.fontMono
                                font.pixelSize: Theme.textXs
                                color: Theme.danger
                                wrapMode: Text.WordWrap
                            }
                        }

                        AppButton {
                            visible: root.repObj.total_tests !== undefined && !root.repObj.passed
                            buttonSize: "sm"
                            variant: "secondary"
                            iconName: Icons.sparkles
                            text: qsTr("Ask AI")
                            onClicked: root.askAgentRequested(
                                qsTr("Diagnose this failed HIL suite (%1): %2")
                                    .arg(String(root.repObj.name || root.selectedSpecPath))
                                    .arg(String(root.repObj.error || "test assertions failed"))
                            )
                        }
                    }
                }

                EmptyState {
                    Layout.fillWidth: true
                    visible: root.testCasesList.length === 0 && !root.repObj.error
                    iconName: Icons.flaskConical
                    title: qsTr("Ready for HIL Regression")
                    description: qsTr("Select a .hil.toml or .hil.json suite above to run hardware assertions and Safe-Off teardown.")
                }

                // Test Case Cards
                Repeater {
                    model: root.testCasesList
                    delegate: Rectangle {
                        id: tcCard
                        required property var modelData
                        readonly property var stepsList: root.toList(modelData.steps)
                        readonly property var tdList: root.toList(modelData.teardown)

                        Layout.fillWidth: true
                        implicitHeight: tcCol.implicitHeight + Theme.s3 * 2
                        radius: Theme.radiusLg
                        color: Theme.bgSurface
                        border.color: tcCard.modelData.passed
                            ? Theme.alpha(Theme.hueEmerald, 0.32)
                            : Theme.alpha(Theme.hueRose, 0.45)
                        border.width: 1

                        ColumnLayout {
                            id: tcCol
                            anchors.fill: parent
                            anchors.margins: Theme.s3
                            spacing: Theme.s2

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.s2

                                Icon {
                                    name: tcCard.modelData.passed ? Icons.circleCheck : Icons.circleX
                                    size: 15
                                    color: tcCard.modelData.passed ? Theme.hueEmerald : Theme.hueRose
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: String(tcCard.modelData.name || "")
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textSm
                                    font.weight: Theme.weightSemiBold
                                    color: Theme.textPrimary
                                    elide: Text.ElideRight
                                }

                                Text {
                                    text: Number(tcCard.modelData.duration_ms || 0).toFixed(1) + " ms"
                                    font.family: Theme.fontMono
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textMuted
                                }
                            }

                            Repeater {
                                model: tcCard.stepsList
                                delegate: RowLayout {
                                    id: stRow
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: Theme.s1 + 2

                                    StatusDot {
                                        size: 6
                                        color: stRow.modelData.passed ? Theme.hueEmerald : Theme.hueRose
                                    }

                                    Text {
                                        text: String(stRow.modelData.op || "")
                                        font.family: Theme.fontMono
                                        font.pixelSize: Theme.textXs
                                        font.weight: Theme.weightMedium
                                        color: Theme.textPrimary
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: String(stRow.modelData.message || "")
                                        font.family: Theme.fontSans
                                        font.pixelSize: Theme.textXs
                                        color: stRow.modelData.passed ? Theme.textSecondary : Theme.danger
                                        elide: Text.ElideRight
                                    }
                                }
                            }

                            // Safe-Off Teardown badge if present
                            RowLayout {
                                visible: tcCard.tdList.length > 0
                                Layout.fillWidth: true
                                spacing: Theme.s1 + 2

                                Icon {
                                    name: Icons.shieldCheck
                                    size: 12
                                    color: Theme.hueLime
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: qsTr("Safe-Off teardown (%1 step(s)) executed").arg(tcCard.tdList.length)
                                    font.family: Theme.fontSans
                                    font.pixelSize: Theme.textXs
                                    color: Theme.textMuted
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
