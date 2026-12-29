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
                leftPadding: 7
                rightPadding: 7
                focusPolicy: Qt.TabFocus
                Accessible.checkable: true
                Accessible.checked: choice.index === control.currentIndex
                onClicked: control.activated(choice.index)

                background: Rectangle {
                    radius: Theme.compactControlRadius - 1
                    color: choice.index === control.currentIndex
                        ? (choice.down ? Theme.selectedControlPressed : choice.hovered ? Theme.selectedControlHover : Theme.selectedControlSurface)
                        : choice.down ? Theme.buttonGhostPressed : choice.hovered ? Theme.buttonGhostHover : Theme.transparent
                    Behavior on color {
                        enabled: choice.enabled && !choice.down
                        ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
                    }
                    border.width: choice.visualFocus ? 2 : 0
                    border.color: Theme.focusRing
                }

                contentItem: Text {
                    text: String(choice.modelData)
                    color: choice.index === control.currentIndex ? Theme.accentSelectionText : Theme.textMuted
                    font.pixelSize: Theme.fontSection
                    font.weight: choice.index === control.currentIndex ? Font.DemiBold : Font.Medium
                    renderType: Theme.controlTextRenderType
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                }
            }
        }
    }
}
