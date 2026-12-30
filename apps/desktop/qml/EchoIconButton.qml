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
    property bool primary: false
    property bool showLabel: false
    property color selectedSurfaceColor: Theme.selectedControlSurface
    property color selectedIconColor: Theme.accentSelectionText
    property color hoverSurfaceColor: Theme.buttonGhostHover
    property int iconSize: Theme.controlIconSize
    property int buttonSize: Theme.compactControlHeight
    property int cornerRadius: Theme.compactControlRadius

    implicitWidth: showLabel ? Math.max(buttonSize, implicitContentWidth + leftPadding + rightPadding) : buttonSize
    implicitHeight: buttonSize
    hoverEnabled: true
    padding: 0
    focusPolicy: Qt.NoFocus
    horizontalPadding: showLabel ? Theme.spaceSm : 0
    display: showLabel ? AbstractButton.TextBesideIcon : AbstractButton.IconOnly
    font.pixelSize: Theme.fontBody
    font.weight: Font.DemiBold
    palette.buttonText: !enabled ? Theme.textDisabled
        : primary ? Theme.primaryControlText
        : selected ? selectedIconColor : Theme.textPrimary
    icon.source: control.source
    icon.width: control.iconSize
    icon.height: control.iconSize
    icon.color: !control.enabled ? Theme.textDisabled
        : control.primary ? Theme.primaryControlText
        : control.selected ? control.selectedIconColor : Theme.controlIconInk

    EchoToolTip {
        hovered: control.hovered && !control.down
        text: control.toolTipText
    }

    Accessible.name: accessibleName

    background: Rectangle {
        radius: cornerRadius
        border.width: control.visualFocus ? 2 : 0
        border.color: Theme.focusRing
        Behavior on color {
            enabled: control.enabled && !control.down
            ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
        }
        color: {
            if (!control.enabled) {
                return control.primary ? Theme.controlQuiet : Theme.transparent
            }
            if (control.primary)
                return control.down ? Theme.primaryControlPressed
                    : control.hovered ? Theme.primaryControlHover : Theme.primaryControl
            if (control.selected)
                return control.down ? Theme.selectedControlPressed
                    : control.hovered ? Theme.selectedControlHover : control.selectedSurfaceColor
            if (control.down || control.checked)
                return Theme.buttonGhostPressed
            return control.hovered ? control.hoverSurfaceColor : Theme.transparent
        }
    }
}
