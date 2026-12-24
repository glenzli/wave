//! Bounded, text-first choice control for effect modes and filter shapes.

pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: control

    property var model: []
    property int currentIndex: 0
    signal activated(int index)

    implicitWidth: choices.implicitWidth + 4
    implicitHeight: Theme.compactControlHeight
    radius: Theme.controlRadius
    color: Theme.panelInset

    RowLayout {
        id: choices
        anchors.fill: parent
        anchors.margins: 2
        spacing: 2

        Repeater {
            model: control.model

            delegate: Button {
                id: choice

                required property int index
                required property var modelData

                objectName: "segmentedChoice-" + index
                Accessible.name: String(choice.modelData)

                Layout.fillWidth: true
                Layout.fillHeight: true
                padding: 0
                leftPadding: 8
                rightPadding: 8
                focusPolicy: Qt.NoFocus
                onClicked: control.activated(choice.index)

                background: Rectangle {
                    radius: Theme.compactControlRadius - 1
                    color: choice.index === control.currentIndex ? Theme.accentSurface : choice.hovered ? Theme.buttonGhostHover : Theme.transparent
                }

                contentItem: Text {
                    text: String(choice.modelData)
                    color: choice.index === control.currentIndex ? Theme.accentSelectionText : Theme.textMuted
                    font.pixelSize: Theme.fontMeta
                    font.weight: choice.index === control.currentIndex ? Font.DemiBold : Font.Normal
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                }
            }
        }
    }
}
