//! Effect search has one keyboard and positioning contract in both editor modes.
import QtQuick
import QtQuick.Controls

Popup {
    id: popup

    property alias effectModel: catalog.effectModel
    property alias targetTitle: catalog.targetTitle
    property alias unavailableLabel: catalog.unavailableLabel
    property Item returnFocus: null
    signal effectAddRequested(string effectId)

    objectName: "effectCatalogPopup"
    parent: Overlay.overlay
    width: parent ? Math.max(0, Math.min(392, parent.width - 2 * Theme.spaceMd)) : 0
    height: parent ? Math.max(0, Math.min(480, parent.height - 2 * Theme.spaceMd)) : 0
    padding: 0
    margins: Theme.spaceMd
    modal: true
    dim: false
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    background: null

    function presentFrom(anchor: Item): void {
        if (!anchor || !parent)
            return;
        returnFocus = anchor;
        const point = anchor.mapToItem(parent, 0, 0);
        const inset = Theme.spaceMd;
        x = Math.max(inset, Math.min(parent.width - width - inset, point.x + anchor.width - width));
        y = Math.max(inset, Math.min(parent.height - height - inset, point.y + anchor.height + Theme.spaceXs));
        open();
    }

    onOpened: catalog.startSearch()
    onClosed: {
        if (returnFocus && returnFocus.visible && returnFocus.enabled)
            returnFocus.forceActiveFocus(Qt.PopupFocusReason);
        returnFocus = null;
    }

    contentItem: EffectCatalog {
        id: catalog
        onEffectAddRequested: effectId => {
            popup.close();
            popup.effectAddRequested(effectId);
        }
    }
}
