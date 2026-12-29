//! Theme-aligned selector shared by the source bin and project inspector.
import QtQuick
import QtQuick.Controls

ComboBox {
    id: control
    property bool indicatorOnly: false
    property int popupMinimumWidth: 0
    readonly property int sideInset: 8
    readonly property int arrowSize: 14
    // Opt-in semantic selection. Rebuilding translated string models resets
    // ComboBox.currentIndex internally, even when the authored value is stable.
    property int selectionIndex: -1
    onSelectionIndexChanged: {
        if (selectionIndex >= 0)
            currentIndex = selectionIndex;
    }
    onModelChanged: Qt.callLater(() => {
        if (control.selectionIndex >= 0)
            control.currentIndex = control.selectionIndex;
    })
    implicitHeight: Theme.controlHeight
    font.pixelSize: Theme.fontBody
    implicitWidth: indicatorOnly ? Theme.compactControlHeight
        : Math.max(implicitBackgroundWidth, implicitContentWidth + leftPadding + rightPadding)
    leftPadding: mirrored ? sideInset + arrowSize + 4 : sideInset
    rightPadding: mirrored ? sideInset : sideInset + arrowSize + 4
    contentItem: Text {
        visible: !control.indicatorOnly
        text: control.displayText
        textFormat: Text.PlainText
        font: control.font
        renderType: Theme.controlTextRenderType
        color: control.enabled ? Theme.textPrimary : Theme.textDisabled
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideMiddle
    }
    indicator: EchoIcon {
        size: control.arrowSize
        x: control.indicatorOnly ? (control.width - width) / 2
            : control.mirrored ? control.sideInset : control.width - width - control.sideInset
        y: (control.height - height) / 2
        source: "qrc:/EchoDesktop/icons/chevron-down.svg"
        color: control.enabled ? Theme.textMuted : Theme.textDisabled
    }
    background: Rectangle {
        radius: Theme.controlRadius
        color: control.down ? Theme.controlPressed
            : control.hovered ? Theme.buttonHoverSurface
            : control.indicatorOnly ? Theme.transparent : Theme.control
        border.width: control.indicatorOnly ? 0 : 1
        border.color: control.activeFocus ? Theme.focusRing : Theme.borderStrong
        Behavior on color {
            enabled: control.enabled && !control.down
            ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
        }
    }

    delegate: ItemDelegate {
        id: option
        required property int index
        readonly property bool selected: index === control.currentIndex
        width: ListView.view ? ListView.view.width : control.width
        implicitHeight: Theme.compactControlHeight
        padding: 0
        leftPadding: 8
        rightPadding: 8
        text: control.textAt(index)
        highlighted: index === control.highlightedIndex
        contentItem: Text {
            text: option.text
            textFormat: Text.PlainText
            font: control.font
            renderType: Theme.controlTextRenderType
            color: option.selected ? Theme.accentSelectionText : Theme.textPrimary
            elide: Text.ElideMiddle
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            radius: Theme.compactControlRadius
            color: option.highlighted || option.selected ? Theme.accentSurface
                : option.hovered ? Theme.buttonGhostHover : Theme.transparent
        }
    }

    popup: Popup {
        y: control.height + 3
        width: Math.max(control.width, control.popupMinimumWidth)
        implicitHeight: contentItem.implicitHeight + topPadding + bottomPadding
        height: Math.min(implicitHeight, Theme.compactControlHeight * 8 + topPadding + bottomPadding)
        padding: 4
        margins: 6
        contentItem: ListView {
            implicitHeight: contentHeight
            clip: true
            model: control.popup.visible ? control.delegateModel : null
            currentIndex: control.highlightedIndex
            boundsBehavior: Flickable.StopAtBounds
            ScrollIndicator.vertical: ScrollIndicator {}
        }
        background: Rectangle {
            color: Theme.panelRaised
            radius: Theme.controlRadius
            border.color: Theme.borderStrong
        }
    }
}
