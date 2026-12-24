//! Source navigation and intake for the Wave waveform workbench.
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop

Rectangle {
    id: rail

    required property var sources
    required property string selectedSourceId
    signal sourceRequested(string sourceId)
    signal importRequested
    signal recordRequested
    signal generateRequested(Item anchor)

    color: Theme.panelRaised
    implicitWidth: Theme.editorRailWidth

    function durationText(millis: real): string {
        const seconds = Math.ceil(Math.max(0, millis) / 1000);
        return Math.floor(seconds / 60) + ":" + String(seconds % 60).padStart(2, "0");
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.workbenchBarHeight
            Layout.leftMargin: Theme.spaceMd
            Layout.rightMargin: Theme.spaceSm
            spacing: 3

            Text {
                Layout.fillWidth: true
                text: qsTr("Sources")
                color: Theme.textPrimary
                font.pixelSize: Theme.fontBody
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            EchoIconButton {
                id: generateButton
                objectName: "generateMaterialButton"
                source: "qrc:/EchoDesktop/icons/sparkles.svg"
                toolTipText: qsTr("Generate a sound")
                onClicked: rail.generateRequested(generateButton)
            }
            EchoIconButton {
                objectName: "recordAudioButton"
                source: "qrc:/EchoDesktop/icons/mic.svg"
                toolTipText: qsTr("Record audio…")
                onClicked: rail.recordRequested()
            }
            EchoIconButton {
                objectName: "openAudioButton"
                source: "qrc:/EchoDesktop/icons/plus.svg"
                toolTipText: qsTr("Open audio…")
                onClicked: rail.importRequested()
            }
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: Theme.border
        }
        ListView {
            id: sourceList
            objectName: "waveSourceList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.margins: Theme.spaceSm
            clip: true
            spacing: 2
            boundsBehavior: Flickable.StopAtBounds
            reuseItems: true
            model: rail.sources
            ScrollBar.vertical: ScrollBar {}

            function revealSelection(): void {
                const index = rail.sources.findIndex(source => source.id === rail.selectedSourceId);
                if (index >= 0)
                    positionViewAtIndex(index, ListView.Contain);
            }
            Connections {
                target: rail
                function onSelectedSourceIdChanged(): void { Qt.callLater(sourceList.revealSelection); }
                function onSourcesChanged(): void { Qt.callLater(sourceList.revealSelection); }
            }
            Component.onCompleted: revealSelection()

            delegate: ItemDelegate {
                id: entry
                required property var modelData
                readonly property bool selected: modelData.id === rail.selectedSourceId

                objectName: "waveSource-" + modelData.id
                text: SoundSemantics.sourceTitle(modelData)
                width: sourceList.width
                implicitHeight: 42
                padding: Theme.spaceSm
                Accessible.checkable: true
                Accessible.checked: selected
                onClicked: rail.sourceRequested(modelData.id)

                background: Rectangle {
                    radius: Theme.compactControlRadius
                    color: entry.selected ? Theme.accentSurface : entry.hovered ? Theme.buttonGhostHover : Theme.transparent
                    border.width: entry.visualFocus ? 1 : 0
                    border.color: Theme.focusRing
                }
                contentItem: RowLayout {
                    spacing: Theme.spaceSm
                    EchoIcon {
                        source: "qrc:/EchoDesktop/icons/waveform.svg"
                        size: 16
                        color: entry.selected ? Theme.accentSelectionText : Theme.textMuted
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        Text {
                            Layout.fillWidth: true
                            text: entry.text
                            textFormat: Text.PlainText
                            elide: Text.ElideMiddle
                            font.pixelSize: Theme.fontBody
                            font.weight: entry.selected ? Font.DemiBold : Font.Medium
                            color: Theme.textPrimary
                        }
                        Text {
                            Layout.fillWidth: true
                            text: rail.durationText(entry.modelData.durationMillis || 0)
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontMeta
                        }
                    }
                }
                ToolTip.visible: hovered && text.length > 0
                ToolTip.text: text
                ToolTip.delay: 650
            }
        }
    }
}
