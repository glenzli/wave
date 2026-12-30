//! In-window command menus use the same surfaces and density as the editor.
import QtQuick
import QtQuick.Controls

Menu {
    id: menu

    property int minimumWidth: 192
    implicitWidth: Math.min(384, Math.max(minimumWidth, implicitContentWidth + leftPadding + rightPadding))
    padding: 5
    margins: Theme.spaceSm
    popupType: Popup.Item

    function popupBelow(anchor: Item, alignRight: bool): void {
        if (opened)
            close();
        else
            popup(anchor, alignRight ? anchor.width - width : 0, anchor.height + Theme.spaceXs);
    }

    delegate: EchoMenuItem {}

    background: Item {
        Rectangle {
            anchors.fill: parent
            anchors.margins: -3
            anchors.topMargin: 0
            anchors.bottomMargin: -6
            radius: Theme.dialogRadius + 2
            color: Theme.shadowSoft
        }
        Rectangle {
            anchors.fill: parent
            anchors.topMargin: 2
            anchors.bottomMargin: -3
            radius: Theme.dialogRadius
            color: Theme.shadowSoft
        }
        Rectangle {
            anchors.fill: parent
            radius: Theme.dialogRadius
            color: Theme.panelRaised
            border.color: Theme.borderStrong
        }
    }
}
