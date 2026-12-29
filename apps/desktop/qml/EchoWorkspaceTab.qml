//! A workspace switch with a compact titlebar-sized hit area.
import QtQuick
import QtQuick.Controls

Button {
    id: tab
    required property url source
    required property string toolTipText
    property bool selected: false
    readonly property color foreground: selected ? Theme.primaryControlText
        : enabled ? Theme.textSecondary : Theme.textDisabled

    implicitWidth: Math.max(76, label.implicitWidth + 22)
    implicitHeight: Theme.controlHeight
    hoverEnabled: true
    padding: 0
    background: Item {
        Rectangle {
            y: 1
            width: parent.width
            height: parent.height
            radius: Theme.compactControlRadius
            visible: tab.selected && !Theme.effectiveDark
            color: Qt.rgba(0, 0, 0, 0.16)
        }
        Rectangle {
            anchors.centerIn: parent
            width: parent.width
            height: parent.height
            radius: Theme.compactControlRadius
            color: tab.selected
                ? (tab.down ? Theme.primaryControlPressed : tab.hovered && tab.enabled ? Theme.primaryControlHover : Theme.primaryControl)
                : tab.down ? Theme.buttonGhostPressed
                : tab.hovered ? Theme.buttonGhostHover : Theme.transparent
            border.width: tab.visualFocus ? 2 : 0
            border.color: Theme.focusRing
            Behavior on color {
                enabled: tab.enabled && !tab.down
                ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
            }
        }
    }
    contentItem: Item {
        Row {
            id: label
            anchors.centerIn: parent
            spacing: 5
            EchoIcon {
                anchors.verticalCenter: parent.verticalCenter
                size: Theme.controlIconSize
                source: tab.source
                color: tab.foreground
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: text.length > 0
                text: tab.text
                font.pixelSize: Theme.fontBody
                font.weight: tab.selected ? Font.DemiBold : Font.Medium
                renderType: Theme.controlTextRenderType
                color: tab.foreground
            }
        }
    }

    Accessible.name: toolTipText
    Accessible.checkable: true
    Accessible.checked: selected
    EchoToolTip {
        hovered: tab.hovered && !tab.down
        text: tab.toolTipText
    }
}
