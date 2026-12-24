//! Delayed tooltip for the compact workbench controls.
import QtQuick
import QtQuick.Controls
import QtQuick.Window

Loader {
    id: hint
    objectName: "echoToolTip"
    required property bool hovered
    required property string text
    active: hovered && text.length > 0

    sourceComponent: ToolTip {
        id: bubble
        readonly property var hostWindow: hint.Window.window
        parent: hint.parent
        text: hint.text
        visible: true
        delay: 500
        margins: Theme.spaceSm
        horizontalPadding: 10
        verticalPadding: 5
        font.pixelSize: Theme.fontSection
        font.weight: Font.Medium
        width: Math.min(implicitWidth, 320, hostWindow ? hostWindow.width - 2 * margins : 320)
        x: parent ? (parent.width - width) / 2 : 0
        y: {
            if (!parent) return 0;
            const below = parent.height + Theme.spaceXs;
            const topInWindow = parent.mapToItem(null, 0, 0).y;
            return hostWindow && topInWindow + below + height + margins > hostWindow.height
                ? -height - Theme.spaceXs : below;
        }

        contentItem: Text {
            text: bubble.text
            textFormat: Text.PlainText
            font: bubble.font
            color: Theme.tooltipText
            wrapMode: Text.Wrap
        }
        background: Rectangle {
            radius: Theme.controlRadius
            color: Theme.tooltipSurface
        }
        enter: Transition {
            NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 100 }
        }
    }
}
