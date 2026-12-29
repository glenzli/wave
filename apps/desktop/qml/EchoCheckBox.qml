//! Compact checked selection with Echo's shared surface and focus colors.
import QtQuick
import QtQuick.Controls

CheckBox {
    id: control
    implicitHeight: Theme.compactControlHeight
    implicitWidth: text.length ? implicitContentWidth + leftPadding + rightPadding : Theme.compactControlHeight
    padding: 4
    leftPadding: text.length ? 26 : 4
    font.pixelSize: Theme.fontBody
    indicator: Rectangle {
        x: control.text.length ? 4 : (control.width-width)/2
        y: (control.height-height)/2
        width: 16; height: 16; radius: 4
        color: control.checked
            ? control.down ? Theme.primaryControlPressed : control.hovered ? Theme.primaryControlHover : Theme.primaryControl
            : control.down ? Theme.controlPressed : control.hovered ? Theme.buttonGhostHover : Theme.control
        border.width: control.visualFocus ? 2 : control.checked ? 0 : 1
        border.color: control.visualFocus ? Theme.focusRing : Theme.borderStrong
        opacity: control.enabled ? 1 : 0.5
        Behavior on color {
            enabled: control.enabled && !control.down
            ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
        }
        Text {
            anchors.centerIn: parent; text: "✓"; visible: control.checked
            color: Theme.primaryControlText; font.pixelSize: 12; font.weight: Font.DemiBold
        }
    }
    contentItem: Text {
        text: control.text; font: control.font; textFormat: Text.PlainText
        renderType: Theme.controlTextRenderType
        color: control.enabled ? Theme.textPrimary : Theme.textDisabled
        verticalAlignment: Text.AlignVCenter
    }
}
