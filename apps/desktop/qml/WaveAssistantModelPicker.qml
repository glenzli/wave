//! The active model and reasoning level, plus a drill-down into real provider catalogs.
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import EchoDesktop

Item {
    id: picker

    required property var assistant
    property real popupWidth: parent.width
    readonly property bool expanded: menu.visible
    readonly property var providers: ["codex", "agy"]
    readonly property string provider: assistant.settings.provider || "codex"
    readonly property var selected: assistant.settings[provider] || ({})
    readonly property var models: catalogRows(provider)
    readonly property var active: models.find(row => row.model === selected.model) || null
    readonly property var efforts: availableEfforts(active)
    readonly property bool usable: active !== null && (!efforts.length || efforts.includes(selected.effort))
    readonly property string label: active ? modelLabel(active) : selected.model || qsTr("Choose model")

    implicitWidth: trigger.implicitWidth
    implicitHeight: trigger.implicitHeight

    function providerLabel(service: string): string {
        return service === "agy" ? "Gemini" : "Codex";
    }

    function catalogRows(service: string): var {
        const catalog = assistant.models[service];
        return catalog ? catalog.models || [] : [];
    }

    function modelLabel(row: var): string {
        return row.displayName || row.model;
    }

    function availableEfforts(row: var): var {
        return row ? (row.supportedReasoningEfforts || []).map(value => value.reasoningEffort) : [];
    }

    function modelDefault(row: var, choices: var): string {
        return row && choices.includes(row.defaultReasoningEffort) ? row.defaultReasoningEffort : choices[0] || "";
    }

    function effortLabel(effort: string): string {
        switch (effort) {
        case "none": return qsTr("None");
        case "minimal": return qsTr("Minimal");
        case "low": return qsTr("Low");
        case "medium": return qsTr("Medium");
        case "high": return qsTr("High");
        case "xhigh": return qsTr("Extra high");
        case "max": return qsTr("Maximum");
        case "ultra": return qsTr("Ultra");
        default: return effort;
        }
    }

    function ensureCatalog(): void {
        if (!assistant.models[provider] && !assistant.modelErrors[provider] && !assistant.busy)
            assistant.loadModels(provider);
    }

    function selectRow(service: string, row: var): void {
        const saved = assistant.settings[service] || ({});
        const choices = availableEfforts(row);
        const effort = saved.model === row.model && choices.includes(saved.effort)
            ? saved.effort : modelDefault(row, choices);
        assistant.selectModel(service, row.model, effort);
    }

    function chooseEffort(effort: string): void {
        if (active && effort && effort !== selected.effort && !assistant.busy)
            assistant.selectModel(provider, active.model, effort);
    }

    function chooseDefault(): void {
        if (!usable && models.length && !assistant.busy)
            selectRow(provider, active || models.find(row => row.isDefault) || models[0]);
    }

    onVisibleChanged: if (!visible) menu.close()

    Connections {
        target: picker.assistant
        function onModelsChanged() { Qt.callLater(picker.chooseDefault); }
        function onStateChanged() { Qt.callLater(picker.chooseDefault); }
    }

    component PickerButton: Button {
        id: button
        padding: Theme.spaceXs
        leftPadding: Theme.spaceSm
        rightPadding: Theme.spaceSm
        implicitHeight: Theme.compactControlHeight
        hoverEnabled: true
        font.pixelSize: Theme.fontBody
        background: Rectangle {
            radius: Theme.compactControlRadius
            border.width: button.visualFocus ? 1 : 0
            border.color: Theme.focusRing
            color: button.highlighted ? Theme.accentSurfaceQuiet
                : button.down ? Theme.buttonGhostPressed : button.hovered ? Theme.buttonGhostHover : Theme.transparent
            Behavior on color {
                enabled: button.enabled && !button.down
                ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
            }
        }
        contentItem: Text {
            text: button.text
            font: button.font
            renderType: Theme.controlTextRenderType
            color: button.enabled ? Theme.textPrimary : Theme.textDisabled
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
        }
    }

    PickerButton {
        id: trigger
        objectName: "waveModelTrigger"
        anchors.right: parent.right
        width: Math.min(picker.width, implicitWidth)
        text: picker.label
        Accessible.name: [picker.providerLabel(picker.provider), text, picker.effortLabel(picker.selected.effort || "")].filter(Boolean).join(" · ")
        ToolTip.visible: hovered && triggerLabel.truncated
        ToolTip.text: Accessible.name
        contentItem: RowLayout {
            spacing: Theme.spaceXs + 2
            Text {
                id: triggerLabel
                Layout.fillWidth: true
                font.pixelSize: trigger.font.pixelSize
                font.weight: Font.DemiBold
                renderType: Theme.controlTextRenderType
                text: trigger.text
                textFormat: Text.PlainText
                color: Theme.textPrimary
                elide: Text.ElideRight
            }
            Text {
                visible: text.length > 0
                text: picker.effortLabel(picker.selected.effort || "")
                font.pixelSize: Theme.fontMeta
                renderType: Theme.controlTextRenderType
                color: Theme.textSecondary
                elide: Text.ElideRight
                Layout.maximumWidth: 75
            }
            EchoIcon {
                source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                size: 12
                rotation: menu.visible ? 180 : 0
            }
        }
        background: Rectangle {
            radius: Theme.controlRadius
            color: trigger.down ? Theme.buttonGhostPressed
                : picker.expanded ? Theme.selectedControlSurface
                : trigger.hovered ? Theme.buttonGhostHover : Theme.transparent
            border.width: trigger.visualFocus ? 1 : 0
            border.color: Theme.focusRing
            Behavior on color {
                enabled: trigger.enabled && !trigger.down
                ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
            }
        }
        onClicked: menu.visible ? menu.close() : menu.open()
    }

    Popup {
        id: menu
        objectName: "waveModelPopover"
        property string page: "summary"
        property string settingsProvider: picker.provider
        parent: trigger
        x: Math.max(-trigger.x - picker.x, trigger.width - width)
        y: -height - Theme.spaceSm
        width: Math.min(278, picker.popupWidth)
        padding: Theme.spaceSm + 2
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent

        function showPage(next: string): void {
            page = next;
            const target = page === "summary" ? modelButton : backButton;
            target.forceActiveFocus(Qt.PopupFocusReason);
        }

        onOpened: {
            showPage("summary");
            picker.ensureCatalog();
        }

        background: Rectangle {
            color: Theme.panelRaised
            radius: Theme.dialogRadius
            border.color: Theme.border
            layer.enabled: menu.visible
            layer.effect: MultiEffect {
                shadowEnabled: true
                shadowColor: "#171717"
                shadowOpacity: Theme.effectiveDark ? 0.46 : 0.17
                shadowVerticalOffset: 4
                shadowBlur: 0.9
                blurMax: 24
            }
        }

        contentItem: ColumnLayout {
            spacing: Theme.spaceXs

            ColumnLayout {
                visible: menu.page === "summary"
                Layout.fillWidth: true
                spacing: Theme.spaceSm

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spaceXs

                    Item {
                        Layout.alignment: Qt.AlignTop
                        implicitWidth: 27
                        implicitHeight: 27
                        EchoIconButton {
                            anchors.fill: parent
                            source: "qrc:/EchoDesktop/icons/refresh.svg"
                            toolTipText: qsTr("Refresh %1 models").arg(picker.providerLabel(picker.provider))
                            visible: !refreshing.running
                            enabled: !picker.assistant.busy
                            focusPolicy: Qt.TabFocus
                            onClicked: picker.assistant.loadModels(picker.provider)
                        }
                        BusyIndicator {
                            id: refreshing
                            anchors.centerIn: parent
                            width: 17
                            height: 17
                            running: picker.assistant.loadingModelProvider === picker.provider
                            visible: running
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0

                        Text {
                            Layout.fillWidth: true
                            visible: text.length > 0
                            text: picker.effortLabel(picker.efforts[Math.round(effortSlider.value)] || "")
                            horizontalAlignment: Text.AlignHCenter
                            font.pixelSize: Theme.fontBody + 3
                            font.weight: Font.Medium
                            color: Theme.accentSelectionText
                            elide: Text.ElideRight
                        }
                        PickerButton {
                            id: modelButton
                            objectName: "waveChooseModel"
                            Layout.fillWidth: true
                            implicitHeight: 25
                            text: picker.label
                            Accessible.name: qsTr("Change model (%1)").arg(text)
                            Accessible.description: picker.providerLabel(picker.provider)
                            contentItem: Item {
                                implicitWidth: modelName.implicitWidth
                                implicitHeight: modelName.implicitHeight
                                RowLayout {
                                    id: modelName
                                    anchors.centerIn: parent
                                    width: Math.min(parent.width, implicitWidth)
                                    spacing: Theme.spaceXs
                                    Text {
                                        Layout.fillWidth: true
                                        text: modelButton.text
                                        textFormat: Text.PlainText
                                        font.pixelSize: Theme.fontBody + 1
                                        elide: Text.ElideRight
                                        color: Theme.textSecondary
                                    }
                                    EchoIcon {
                                        source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                                        size: 13
                                        rotation: -90
                                    }
                                }
                            }
                            onClicked: menu.showPage("models")
                        }
                    }

                    Item {
                        Layout.alignment: Qt.AlignTop
                        implicitWidth: 27
                        implicitHeight: 27
                        EchoIconButton {
                            objectName: "waveResetReasoning"
                            anchors.fill: parent
                            visible: picker.efforts.length > 1
                            source: "qrc:/EchoDesktop/icons/reset-all.svg"
                            toolTipText: qsTr("Reset reasoning to model default")
                            focusPolicy: Qt.TabFocus
                            enabled: !picker.assistant.busy
                                && picker.selected.effort !== picker.modelDefault(picker.active, picker.efforts)
                            onClicked: picker.chooseEffort(picker.modelDefault(picker.active, picker.efforts))
                        }
                    }
                }

                Slider {
                    id: effortSlider
                    objectName: "waveReasoningSlider"
                    visible: picker.efforts.length > 1
                    enabled: !picker.assistant.busy
                    Layout.fillWidth: true
                    implicitHeight: 28
                    readonly property int thumbSize: 17
                    from: 0
                    to: Math.max(0, picker.efforts.length - 1)
                    stepSize: 1
                    snapMode: Slider.SnapAlways
                    value: Math.min(to, Math.max(0, picker.efforts.indexOf(picker.selected.effort)))
                    Accessible.name: qsTr("Reasoning")
                    Accessible.description: picker.effortLabel(picker.efforts[Math.round(value)] || "")

                    background: Rectangle {
                        x: effortSlider.leftPadding
                        y: Math.round((effortSlider.height - height) / 2)
                        width: effortSlider.availableWidth
                        height: 12
                        radius: height / 2
                        color: Theme.effectiveDark ? Theme.track : "#e3e8ef"

                        Rectangle {
                            width: effortSlider.visualPosition * (parent.width - effortSlider.thumbSize) + effortSlider.thumbSize / 2
                            height: parent.height
                            radius: parent.radius
                            color: Theme.accent
                        }
                        Repeater {
                            model: picker.efforts.length
                            delegate: Rectangle {
                                required property int index
                                x: (effortSlider.thumbSize - width) / 2
                                    + index / Math.max(1, effortSlider.to) * (parent.width - effortSlider.thumbSize)
                                anchors.verticalCenter: parent.verticalCenter
                                width: 3
                                height: width
                                radius: width / 2
                                color: index <= effortSlider.value ? Theme.accentText : Theme.textMuted
                                opacity: 0.55
                            }
                        }
                    }

                    handle: Rectangle {
                        x: effortSlider.leftPadding + effortSlider.visualPosition * (effortSlider.availableWidth - width)
                        y: Math.round((effortSlider.height - height) / 2)
                        implicitWidth: effortSlider.thumbSize
                        implicitHeight: effortSlider.thumbSize
                        radius: width / 2
                        color: Theme.effectiveDark ? Theme.textSecondary : Theme.panelRaised
                        border.width: effortSlider.visualFocus || effortSlider.pressed ? 2 : 1
                        border.color: effortSlider.visualFocus || effortSlider.pressed ? Theme.accent : Theme.borderStrong
                        layer.enabled: visible
                        layer.effect: MultiEffect {
                            shadowEnabled: true
                            shadowColor: "#171717"
                            shadowOpacity: Theme.effectiveDark ? 0.5 : 0.26
                            shadowVerticalOffset: 1
                            shadowBlur: 0.6
                            blurMax: 6
                        }
                    }

                    onMoved: if (!pressed) picker.chooseEffort(picker.efforts[Math.round(value)] || "")
                    onPressedChanged: if (!pressed) picker.chooseEffort(picker.efforts[Math.round(value)] || "")
                }
            }

            RowLayout {
                visible: menu.page !== "summary"
                Layout.fillWidth: true
                EchoIconButton {
                    id: backButton
                    objectName: "waveModelBack"
                    source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                    rotation: 90
                    toolTipText: qsTr("Back")
                    focusPolicy: Qt.TabFocus
                    onClicked: menu.showPage(menu.page === "settings" ? "models" : "summary")
                }
                Text {
                    Layout.fillWidth: true
                    text: menu.page === "settings" ? qsTr("Provider settings") : qsTr("Choose model")
                    font.pixelSize: Theme.fontBody
                    font.weight: Font.DemiBold
                    color: Theme.textPrimary
                }
                EchoIconButton {
                    objectName: "waveProviderSettings"
                    visible: menu.page === "models"
                    source: "qrc:/EchoDesktop/icons/tune.svg"
                    toolTipText: qsTr("Provider settings")
                    focusPolicy: Qt.TabFocus
                    onClicked: {
                        menu.settingsProvider = picker.provider;
                        menu.showPage("settings");
                    }
                }
            }

            ScrollView {
                id: modelList
                objectName: "waveModelList"
                visible: menu.page === "models"
                Layout.fillWidth: true
                implicitHeight: Math.min(226, modelGroups.implicitHeight)
                contentWidth: availableWidth
                contentHeight: modelGroups.implicitHeight
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                clip: true

                ColumnLayout {
                    id: modelGroups
                    width: modelList.availableWidth
                    spacing: Theme.spaceXs

                    Repeater {
                        model: picker.providers
                        delegate: ColumnLayout {
                            id: group
                            required property string modelData
                            readonly property var catalog: picker.assistant.models[modelData]
                            readonly property var rows: picker.catalogRows(modelData)
                            readonly property bool loading: picker.assistant.loadingModelProvider === modelData
                            readonly property bool failed: !!picker.assistant.modelErrors[modelData]
                            Layout.fillWidth: true
                            spacing: 1

                            RowLayout {
                                Layout.fillWidth: true
                                Layout.leftMargin: Theme.spaceSm
                                Text {
                                    Layout.fillWidth: true
                                    text: picker.providerLabel(group.modelData)
                                    font.pixelSize: Theme.fontMeta
                                    font.weight: Font.DemiBold
                                    color: Theme.textMuted
                                }
                                PickerButton {
                                    objectName: "waveLoadModels-" + group.modelData
                                    visible: !group.catalog && !group.loading
                                    text: qsTr("Load models")
                                    Accessible.name: qsTr("Load %1 models").arg(picker.providerLabel(group.modelData))
                                    font.pixelSize: Theme.fontMeta
                                    enabled: !picker.assistant.busy
                                    onClicked: picker.assistant.loadModels(group.modelData)
                                }
                                EchoIconButton {
                                    visible: !!group.catalog
                                    source: "qrc:/EchoDesktop/icons/refresh.svg"
                                    toolTipText: qsTr("Refresh %1 models").arg(picker.providerLabel(group.modelData))
                                    buttonSize: 23
                                    iconSize: 14
                                    focusPolicy: Qt.TabFocus
                                    enabled: !picker.assistant.busy
                                    onClicked: picker.assistant.loadModels(group.modelData)
                                }
                                BusyIndicator {
                                    visible: group.loading
                                    running: visible
                                    implicitWidth: 20
                                    implicitHeight: 20
                                }
                            }

                            Text {
                                visible: group.loading || group.failed || (!!group.catalog && !group.rows.length)
                                Layout.fillWidth: true
                                Layout.leftMargin: Theme.spaceSm
                                text: group.loading ? qsTr("Loading provider models…")
                                    : group.failed ? qsTr("Could not load models") : qsTr("No models available")
                                color: group.failed ? Theme.warningText : Theme.textMuted
                                font.pixelSize: Theme.fontMeta
                            }

                            Repeater {
                                model: group.rows
                                delegate: PickerButton {
                                    id: modelRow
                                    required property var modelData
                                    objectName: "waveModel-" + group.modelData + "-" + modelData.model
                                    Layout.fillWidth: true
                                    highlighted: group.modelData === picker.provider && modelData.model === picker.selected.model
                                    enabled: !picker.assistant.busy
                                    text: picker.modelLabel(modelData)
                                    Accessible.checkable: true
                                    Accessible.checked: highlighted
                                    ToolTip.visible: hovered && rowLabel.truncated
                                    ToolTip.text: text
                                    contentItem: RowLayout {
                                        spacing: Theme.spaceSm
                                        Text {
                                            id: rowLabel
                                            Layout.fillWidth: true
                                            text: modelRow.text
                                            textFormat: Text.PlainText
                                            font: modelRow.font
                                            color: modelRow.highlighted ? Theme.accentSelectionText : Theme.textPrimary
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            visible: modelRow.highlighted
                                            text: "✓"
                                            color: Theme.accentSelectionText
                                            font.pixelSize: 14
                                        }
                                    }
                                    onClicked: {
                                        picker.selectRow(group.modelData, modelData);
                                        menu.showPage("summary");
                                    }
                                }
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                id: providerSettings
                visible: menu.page === "settings"
                Layout.fillWidth: true
                spacing: Theme.spaceSm
                readonly property var settings: picker.assistant.settings[menu.settingsProvider] || ({})
                readonly property var catalog: picker.assistant.models[menu.settingsProvider] || ({})

                EchoComboBox {
                    Layout.fillWidth: true
                    model: picker.providers.map(service => picker.providerLabel(service))
                    selectionIndex: picker.providers.indexOf(menu.settingsProvider)
                    Accessible.name: qsTr("Provider")
                    enabled: !picker.assistant.busy
                    onActivated: index => menu.settingsProvider = picker.providers[index]
                }
                Text {
                    text: qsTr("CLI executable (optional)")
                    font.pixelSize: Theme.fontMeta
                    color: Theme.textMuted
                }
                RowLayout {
                    Layout.fillWidth: true
                    EchoTextField {
                        id: pathField
                        objectName: "waveProviderExecutable"
                        Layout.fillWidth: true
                        text: providerSettings.settings.executable || ""
                        placeholderText: qsTr("Automatic discovery")
                        enabled: !picker.assistant.busy
                    }
                    EchoButton {
                        text: qsTr("Apply")
                        ghost: true
                        enabled: !picker.assistant.busy
                        onClicked: {
                            picker.assistant.configure(menu.settingsProvider, pathField.text);
                            picker.assistant.loadModels(menu.settingsProvider);
                        }
                    }
                }
                Text {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: picker.assistant.loadingModelProvider === menu.settingsProvider ? qsTr("Loading provider models…")
                        : picker.assistant.modelErrors[menu.settingsProvider] ? qsTr("Could not load models") : providerSettings.catalog.version || ""
                    font.pixelSize: Theme.fontMeta
                    color: Theme.textMuted
                    elide: Text.ElideRight
                }
            }
        }
    }
}
