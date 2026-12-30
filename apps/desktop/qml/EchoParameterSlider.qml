//! Compact parameter row with a centered reference and optional numeric entry.
//! The caller owns live preview, mutation and history.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: field

    property string label: ""
    property string accessibleName: label
    property alias value: slider.value
    property alias from: slider.from
    property alias to: slider.to
    property alias stepSize: slider.stepSize
    property string valueText: ""
    property int labelWidth: label.length > 0 ? 72 : 0
    property int labelPixelSize: Theme.fontBody
    property int valueWidth: 64
    property int maximumTrackWidth: Theme.editorControlTrackWidth
    property real neutralValue: from
    property bool showNeutralMarker: false
    property bool fillFromMinimum: false

    property bool valueEditable: false
    property real inputScale: 1
    property int inputDecimals: 0
    readonly property string editLabel: qsTr("Edit %1").arg(accessibleName)
    property bool editingValue: false

    signal edited(real value)
    signal gestureStarted
    signal gestureFinished

    implicitHeight: Theme.compactControlHeight

    function editValue(): void {
        if (!enabled || !valueEditable || slider.pressed)
            return;
        editingValue = true;
        const editor = valueEntry.item;
        editor.text = Number(value / inputScale).toLocaleString(Qt.locale(), "f", inputDecimals);
        editor.forceActiveFocus();
        editor.selectAll();
    }

    function finishValueEdit(accept: bool, restoreFocus: bool): void {
        if (!editingValue)
            return;
        const editor = valueEntry.item;
        const next = accept && editor.acceptableInput && editor.text.trim().length > 0
            ? Math.round(Number.fromLocaleString(Qt.locale(), editor.text) * inputScale) : value;
        editingValue = false;
        if (next !== value)
            edited(next);
        if (restoreFocus)
            valueReadout.forceActiveFocus(Qt.TabFocusReason);
    }

    RowLayout {
        anchors.fill: parent
        spacing: Theme.spaceSm

        Text {
            visible: field.label.length > 0
            Layout.preferredWidth: field.labelWidth
            Layout.minimumWidth: field.labelWidth
            text: field.label
            color: field.enabled ? Theme.textSecondary : Theme.textDisabled
            font.pixelSize: field.labelPixelSize
            renderType: Theme.controlTextRenderType
            horizontalAlignment: Text.AlignRight
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }

        Slider {
            id: slider

            Layout.fillWidth: true
            Layout.minimumWidth: 70
            Layout.preferredWidth: field.maximumTrackWidth
            Layout.maximumWidth: field.maximumTrackWidth
            implicitHeight: Theme.smallControlHeight
            enabled: field.enabled
            hoverEnabled: true
            snapMode: Slider.SnapAlways
            Accessible.name: field.accessibleName
            Accessible.description: field.valueText

            background: Item {
                id: groove
                x: slider.leftPadding
                width: slider.availableWidth
                height: slider.height

                readonly property real inset: grip.width / 2
                readonly property real travel: Math.max(0, width - 2 * inset)
                readonly property real faderX: inset + travel * slider.visualPosition
                readonly property real neutral: Math.max(0, Math.min(1,
                    (field.neutralValue - slider.from) / Math.max(0.0001, slider.to - slider.from)))
                readonly property real neutralX: inset + travel * (slider.mirrored ? 1 - neutral : neutral)
                readonly property real fillStart: field.fillFromMinimum
                    ? inset + (slider.mirrored ? travel : 0) : neutralX

                Rectangle {
                    anchors.fill: parent
                    anchors.topMargin: 2
                    anchors.bottomMargin: 2
                    radius: Theme.compactControlRadius
                    color: slider.pressed ? Qt.alpha(Theme.accent, 0.10)
                        : slider.hovered || slider.visualFocus ? Qt.alpha(Theme.accent, 0.06) : Theme.transparent
                    Behavior on color {
                        enabled: slider.enabled && !slider.pressed
                        ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
                    }
                }
                Rectangle {
                    x: groove.inset
                    width: groove.travel
                    anchors.verticalCenter: parent.verticalCenter
                    height: 5
                    radius: height / 2
                    color: slider.enabled ? Theme.track : Theme.border
                }
                Rectangle {
                    visible: field.fillFromMinimum || field.showNeutralMarker
                    x: Math.min(groove.faderX, groove.fillStart)
                    anchors.verticalCenter: parent.verticalCenter
                    height: 5
                    radius: height / 2
                    width: Math.abs(groove.faderX - groove.fillStart)
                    color: slider.enabled ? Qt.alpha(Theme.accent, 0.72) : Theme.textDisabled
                }
                Rectangle {
                    visible: field.showNeutralMarker
                    x: Math.round(groove.neutralX - width / 2)
                    anchors.verticalCenter: parent.verticalCenter
                    width: 1
                    height: 11
                    color: slider.enabled ? Theme.textMuted : Theme.textDisabled
                }
            }

            handle: Rectangle {
                id: grip
                x: slider.leftPadding + slider.visualPosition * (slider.availableWidth - width)
                y: Math.round((slider.height - height) / 2)
                implicitWidth: 15
                implicitHeight: 16
                radius: 5
                color: slider.pressed ? Theme.selectedControlSurface
                    : slider.enabled ? Theme.panelRaised : Theme.controlQuiet
                border.width: slider.visualFocus ? 2 : 1
                border.color: !slider.enabled ? Theme.borderStrong
                    : slider.pressed || slider.visualFocus ? Theme.focusRing : Theme.accentBorder

                Rectangle {
                    anchors.centerIn: parent
                    width: 1
                    height: 7
                    color: slider.enabled ? Theme.textMuted : Theme.textDisabled
                }
            }

            onPressedChanged: {
                if (pressed)
                    field.gestureStarted();
                else
                    field.gestureFinished();
            }
            onMoved: field.edited(value)
        }

        Item {
            id: valueReadout
            objectName: "faderReadout"
            visible: field.valueWidth > 0
            Layout.preferredWidth: field.valueWidth
            Layout.minimumWidth: field.valueWidth
            Layout.preferredHeight: Theme.smallControlHeight
            activeFocusOnTab: field.enabled && field.valueEditable && !field.editingValue
            Accessible.role: field.valueEditable ? Accessible.Button : Accessible.StaticText
            Accessible.name: field.valueEditable ? field.editLabel : field.valueText
            Accessible.description: field.valueEditable ? field.valueText : ""
            Accessible.onPressAction: field.editValue()
            Keys.onReturnPressed: field.editValue()
            Keys.onEnterPressed: field.editValue()
            Keys.onSpacePressed: field.editValue()

            Rectangle {
                anchors.fill: parent
                visible: field.valueEditable && !field.editingValue
                radius: Theme.compactControlRadius
                color: valueHover.hovered ? Theme.buttonHoverSurface : Theme.transparent
                border.width: valueReadout.activeFocus && field.enabled ? 1 : 0
                border.color: Theme.focusRing
                Behavior on color { ColorAnimation { duration: Theme.controlHoverMillis } }
            }
            Text {
                anchors.fill: parent
                anchors.rightMargin: field.valueEditable ? Theme.spaceXs : 0
                visible: !field.editingValue
                text: field.valueText
                color: field.enabled ? Theme.textPrimary : Theme.textDisabled
                font.family: "Menlo"
                font.pixelSize: Theme.fontSection
                font.weight: Font.Medium
                horizontalAlignment: Text.AlignRight
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideLeft
            }
            HoverHandler { id: valueHover; enabled: field.enabled && field.valueEditable && !field.editingValue }
            TapHandler {
                enabled: valueHover.enabled
                onTapped: field.editValue()
            }
            Loader {
                id: valueEntry
                anchors.fill: parent
                active: field.editingValue
                sourceComponent: EchoTextField {
                    objectName: "faderValueEditor"
                    padding: Theme.spaceXs
                    font.family: "Menlo"
                    font.pixelSize: Theme.fontSection
                    horizontalAlignment: TextInput.AlignRight
                    Accessible.name: field.editLabel
                    validator: DoubleValidator {
                        bottom: slider.from / field.inputScale
                        top: slider.to / field.inputScale
                        decimals: field.inputDecimals
                        notation: DoubleValidator.StandardNotation
                        locale: Qt.locale().name
                    }
                    onAccepted: field.finishValueEdit(true, true)
                    onEditingFinished: field.finishValueEdit(true, false)
                    Keys.onEscapePressed: field.finishValueEdit(false, true)
                }
            }
        }
    }
}
