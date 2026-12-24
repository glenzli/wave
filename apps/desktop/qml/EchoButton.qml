//! EchoButton: text button for dialogs and primary actions, using theme
//! tokens. Toolbar actions prefer EchoIconButton.

import QtQuick
import QtQuick.Controls

Button {
    id: root

    property color backgroundColor: Theme.accent
    property color textColor: ghost ? Theme.textPrimary : Theme.accentText
    property bool ghost: false
    property bool compact: false
    /// Selected state for toggle groups (accent-tinted ghost).
    property bool selected: false

    implicitHeight: compact ? Theme.compactControlHeight : Theme.controlHeight
    implicitWidth: compact ? implicitContentWidth + leftPadding + rightPadding
                           : Math.max(72, implicitContentWidth + 24)
    padding: 8
    verticalPadding: compact ? Theme.spaceXs : padding
    font.pixelSize: compact ? Theme.fontSection : Theme.fontBody

    background: Rectangle {
        radius: root.compact ? Theme.compactControlRadius : Theme.controlRadius
        border.width: root.visualFocus || (!root.compact && (root.ghost || root.selected)) ? 1 : 0
        border.color: root.visualFocus ? Theme.focusRing : root.selected ? Theme.accent : Theme.buttonBorder
        color: {
            if (!root.enabled) {
                return root.compact && root.ghost ? Theme.transparent : Theme.controlQuiet
            }
            if (root.selected) {
                return root.down ? Theme.accentSurface
                                 : root.hovered ? Theme.accentSurface
                                                : Theme.accentSurfaceQuiet
            }
            if (root.ghost) {
                return root.down ? Theme.buttonGhostPressed
                                 : root.hovered ? Theme.buttonGhostHover
                                                : Theme.transparent
            }
            return root.down ? Qt.darker(root.backgroundColor, 1.15)
                             : root.hovered ? Qt.lighter(root.backgroundColor, 1.1)
                                            : root.backgroundColor
        }
    }

    contentItem: Text {
        text: root.text
        color: !root.enabled ? Theme.textDisabled
                             : root.selected ? Theme.accentSelectionText : root.textColor
        font: root.font
        elide: root.compact ? Text.ElideRight : Text.ElideNone
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
}
