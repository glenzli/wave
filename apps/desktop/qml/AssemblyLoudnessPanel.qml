//! Compact readouts for the selected post-fader bus or the main mix.
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: meter
    objectName: "mixerLoudnessPanel"
    required property var reading
    property int busIndex: -1
    property string busName: ""
    property bool preferMaster: false
    readonly property int target: !visible ? -2 : preferMaster || busIndex < 0 ? -1 : busIndex
    signal resetRequested

    radius: Theme.panelRadius
    color: Theme.surfaceSubtle
    border.color: Theme.border
    implicitHeight: content.implicitHeight + 2 * Theme.spaceSm

    ColumnLayout {
        id: content
        anchors.fill: parent
        anchors.margins: Theme.spaceSm
        spacing: Theme.spaceXs

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceXs

            EchoComboBox {
                objectName: "mixerLoudnessTarget"
                Layout.fillWidth: true
                implicitHeight: Theme.compactControlHeight
                textRole: "name"
                model: meter.busIndex < 0 ? [{name: qsTr("Master output")}]
                    : [{name: meter.busName}, {name: qsTr("Master output")}]
                selectionIndex: meter.busIndex < 0 ? 0 : meter.preferMaster ? 1 : 0
                Accessible.name: qsTr("Loudness measurement output")
                onActivated: index => {
                    if (meter.busIndex >= 0)
                        meter.preferMaster = index === 1;
                }
            }

            EchoIconButton {
                objectName: "mixerLoudnessReset"
                source: "qrc:/EchoDesktop/icons/reset-all.svg"
                toolTipText: qsTr("Reset loudness and peak")
                buttonSize: Theme.compactControlHeight
                onClicked: meter.resetRequested()
            }
        }

        GridLayout {
            Layout.fillWidth: true
            columns: 3
            uniformCellWidths: true
            columnSpacing: Theme.spaceSm
            MeterValue {
                label: qsTr("Short-term")
                unit: "LUFS"
                value: meter.reading?.shortTermLufs
            }
            MeterValue {
                label: qsTr("Integrated")
                unit: "LUFS"
                value: meter.reading?.integratedLufs
            }
            MeterValue {
                label: qsTr("True peak")
                unit: "dBTP"
                value: meter.reading?.truePeakDbtp
                warning: value >= 0
            }
        }
    }

    component MeterValue: ColumnLayout {
        id: cell
        Layout.fillWidth: true
        spacing: 1
        required property string label
        required property string unit
        property var value: undefined
        property bool warning: false
        Text {
            text: cell.label
            font.pixelSize: Theme.fontMeta
            color: Theme.textSecondary
        }
        Text {
            text: (Number.isFinite(cell.value)
                ? Number(cell.value).toLocaleString(Qt.locale(), "f", 1) : "—") + " " + cell.unit
            font.pixelSize: Theme.fontSection
            font.weight: Font.DemiBold
            color: cell.warning ? Theme.destructiveText : Theme.textPrimary
        }
    }
}
