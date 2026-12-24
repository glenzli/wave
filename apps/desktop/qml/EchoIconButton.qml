//! EchoIconButton: icon-first ghost toolbar button with tooltip and optional
//! checkable selection. Mirrors Shadow's ShadowIconButton contract.

import QtQuick
import QtQuick.Controls

Button {
    id: control

    property url source
    property string toolTipText: ""
    property string accessibleName: toolTipText
    property bool selected: checkable && checked
    property color selectedSurfaceColor: Theme.accentSurfaceQuiet
    property color selectedIconColor: Theme.accentSelectionText
    property color hoverSurfaceColor: Theme.buttonGhostHover
    property int iconSize: 16
    property int buttonSize: Theme.compactControlHeight
    property int cornerRadius: Theme.compactControlRadius

    implicitWidth: buttonSize
    implicitHeight: buttonSize
    hoverEnabled: true
    padding: 0
    focusPolicy: Qt.NoFocus
    display: AbstractButton.IconOnly
    icon.source: control.source
    icon.width: control.iconSize
    icon.height: control.iconSize
    icon.color: !control.enabled ? Theme.textDisabled
        : control.selected ? control.selectedIconColor : Theme.textSecondary

    EchoToolTip {
        hovered: control.hovered && !control.down
        text: control.toolTipText
    }

    Accessible.name: accessibleName

    background: Rectangle {
        radius: cornerRadius
        Behavior on color { ColorAnimation { duration: 100 } }
        color: {
            if (!control.enabled) {
                return Theme.transparent
            }
            if (control.down || control.checked) {
                return control.selected ? Theme.accentSurface
                                        : Theme.buttonGhostPressed
            }
            if (control.hovered) {
                return control.selected ? Theme.accentSurface : control.hoverSurfaceColor
            }
            return control.selected ? control.selectedSurfaceColor : Theme.transparent
        }
    }
}
