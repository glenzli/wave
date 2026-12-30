//! A compact command with a native MenuItem's keyboard and accessibility behavior.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

MenuItem {
    id: command

    property bool destructive: false
    readonly property color ink: !enabled ? Theme.textDisabled
        : destructive ? Theme.destructiveText : Theme.textPrimary

    implicitHeight: Theme.compactControlHeight + 2
    horizontalPadding: Theme.spaceSm
    verticalPadding: Theme.spaceXs
    hoverEnabled: true
    font.pixelSize: Theme.fontBody
    font.weight: Font.Medium
    indicator: null
    arrow: null

    contentItem: RowLayout {
        spacing: Theme.spaceSm

        EchoIcon {
            visible: command.icon.source.toString().length > 0
            size: 15
            source: command.icon.source
            color: command.destructive || !command.enabled ? command.ink : Theme.controlIconInk
        }
        Text {
            Layout.fillWidth: true
            text: command.text
            textFormat: Text.PlainText
            font: command.font
            renderType: Theme.controlTextRenderType
            color: command.ink
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
        }
        Text {
            visible: command.checkable
            text: command.checked ? "✓" : ""
            color: command.ink
            Layout.preferredWidth: 12
            horizontalAlignment: Text.AlignHCenter
        }
        EchoIcon {
            visible: !!command.subMenu
            size: 13
            rotation: command.mirrored ? 90 : -90
            source: "qrc:/EchoDesktop/icons/chevron-down.svg"
            color: command.ink
        }
    }

    background: Rectangle {
        radius: Theme.compactControlRadius
        color: !command.enabled ? Theme.transparent
            : command.destructive && (command.highlighted || command.hovered || command.down)
                ? Qt.alpha(Theme.destructiveText, command.down ? 0.16 : 0.09)
            : command.down ? Theme.buttonGhostPressed
            : command.highlighted || command.hovered ? Theme.buttonGhostHover : Theme.transparent
        border.width: command.visualFocus ? 1 : 0
        border.color: Theme.focusRing
        Behavior on color {
            enabled: command.enabled && !command.down
            ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
        }
    }
}
