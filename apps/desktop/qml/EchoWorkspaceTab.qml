//! A workspace switch with a compact titlebar-sized hit area.
import QtQuick
import QtQuick.Controls

Button {
    id: tab
    required property url source
    required property string toolTipText
    property bool selected: false
    readonly property color foreground: !enabled ? Theme.textDisabled
        : selected ? Theme.accentSelectionText : Theme.textSecondary

    implicitWidth: Math.max(38, label.implicitWidth + 18)
    implicitHeight: Theme.compactControlHeight
    hoverEnabled: true
    padding: 0
    background: Item {
        Rectangle {
            anchors.centerIn: parent
            width: parent.width
            height: Math.min(parent.height, Theme.compactControlHeight)
            radius: Theme.compactControlRadius
            color: tab.selected ? Theme.panelRaised
                : tab.down ? Theme.buttonGhostPressed
                : tab.hovered ? Theme.buttonGhostHover : Theme.transparent
            border.width: tab.selected || tab.visualFocus ? 1 : 0
            border.color: tab.visualFocus ? Theme.focusRing : Theme.border
        }
    }
    contentItem: Item {
        Row {
            id: label
            anchors.centerIn: parent
            spacing: 5
            EchoIcon {
                anchors.verticalCenter: parent.verticalCenter
                size: 15
                source: tab.source
                color: tab.foreground
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: text.length > 0
                text: tab.text
                font.pixelSize: Theme.fontSection
                font.weight: tab.selected ? Font.DemiBold : Font.Medium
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
