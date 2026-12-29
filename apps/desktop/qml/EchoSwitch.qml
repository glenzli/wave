//! Compact Echo-native switch. It replaces platform-default toggles so the
//! editing surface keeps one interaction language in light and dark themes.

import QtQuick

Item {
    id: control

    property bool checked: false
    property string accessibleName: ""
    property string toolTipText: ""
    signal toggled(bool checked)

    implicitWidth: Theme.controlHeight
    implicitHeight: Theme.smallControlHeight
    opacity: enabled ? 1 : 0.55
    activeFocusOnTab: true

    Accessible.role: Accessible.CheckBox
    Accessible.name: accessibleName
    Accessible.checkable: true
    Accessible.checked: checked
    Accessible.onToggleAction: control.requestToggle()
    Accessible.onPressAction: control.requestToggle()

    function requestToggle(): void {
        if (enabled)
            toggled(!checked);
    }

    Keys.onSpacePressed: event => {
        if (!event.isAutoRepeat)
            control.requestToggle();
        event.accepted = true;
    }

    Rectangle {
        id: track
        objectName: "switchTrack"
        anchors.centerIn: parent
        width: Math.min(Theme.compactControlHeight, parent.width)
        height: Math.min(16, parent.height)
        radius: height / 2
        color: control.checked
            ? tap.pressed ? Theme.primaryControlPressed : hover.hovered ? Theme.primaryControlHover : Theme.primaryControl
            : tap.pressed ? Theme.controlPressed : hover.hovered ? Theme.selectedControlHover : Theme.switchOffSurface
        border.width: control.activeFocus ? 2 : control.checked ? 0 : 1
        border.color: control.activeFocus ? Theme.focusRing : Theme.borderStrong

        Behavior on color {
            enabled: control.enabled && !tap.pressed
            ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
        }
        Rectangle {
            objectName: "switchThumb"
            width: track.height - 4
            height: width
            radius: width / 2
            anchors.verticalCenter: track.verticalCenter
            x: control.checked ? track.width - width - 2 : 2
            color: control.checked ? Theme.primaryControlText : Theme.switchThumb
            border.width: control.checked || Theme.effectiveDark ? 0 : 1
            border.color: Theme.border

            Behavior on x {
                NumberAnimation {
                    duration: 120
                    easing.type: Easing.OutCubic
                }
            }
        }
    }

    HoverHandler {
        id: hover
    }
    EchoToolTip {
        hovered: hover.hovered && !!control.toolTipText
        text: control.toolTipText
    }
    TapHandler {
        id: tap
        enabled: control.enabled
        onTapped: {
            control.forceActiveFocus(Qt.MouseFocusReason);
            control.requestToggle();
        }
    }
}
