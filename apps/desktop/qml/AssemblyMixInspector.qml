//! Track and bus controls for the arrangement's shared mix plan.
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: panel
    objectName: "assemblyMixInspector"
    required property var workspace
    property bool showBuses: false
    property string trackId: ""
    property string busId: ""
    property int openInsert: -1
    readonly property int trackIndex: Math.max(0, workspace.tracks.findIndex(track => track.id === trackId))
    readonly property int busIndex: Math.max(0, workspace.buses.findIndex(bus => bus.id === busId))
    readonly property var track: workspace.tracks[trackIndex] || null
    readonly property var strip: showBuses ? workspace.buses[busIndex] || null : track
    readonly property string stripId: strip ? strip.id : ""
    readonly property var inserts: strip ? strip.inserts || [] : []
    readonly property var sends: track ? track.sends || [] : []
    readonly property var sendTargets: track ? workspace.buses.filter(bus =>
        bus.id !== track.outputBusId && !sends.some(send => send.busId === bus.id)) : []
    color: Theme.panelRaised
    onStripIdChanged: openInsert = -1

    readonly property var effectTypes: [
        {kind: "high_pass", title: qsTr("High-pass filter"), defaults: {cutoffHertz: 80}, fields: [
            {key: "cutoffHertz", title: qsTr("Cutoff (Hz)"), from: 20, to: 240}
        ]},
        {kind: "equalizer", title: qsTr("Equalizer"), defaults: {lowCentibels: 0, midCentibels: 0, midHertz: 1000, highCentibels: 0}, fields: [
            {key: "lowCentibels", title: qsTr("Low shelf (dB)"), from: -1200, to: 1200, step: 50, scale: 100},
            {key: "midCentibels", title: qsTr("Mid gain (dB)"), from: -1200, to: 1200, step: 50, scale: 100},
            {key: "midHertz", title: qsTr("Mid frequency (Hz)"), from: 20, to: 20000, step: 10},
            {key: "highCentibels", title: qsTr("High shelf (dB)"), from: -1200, to: 1200, step: 50, scale: 100}
        ]},
        {kind: "compressor", title: qsTr("Compressor"), defaults: {thresholdCentibels: -1800, ratioTenths: 30, attackMillis: 10, releaseMillis: 120, makeupCentibels: 0}, fields: [
            {key: "thresholdCentibels", title: qsTr("Threshold (dB)"), from: -6000, to: 0, step: 50, scale: 100},
            {key: "ratioTenths", title: qsTr("Ratio"), from: 10, to: 200, scale: 10},
            {key: "attackMillis", title: qsTr("Attack (ms)"), from: 1, to: 200},
            {key: "releaseMillis", title: qsTr("Release (ms)"), from: 20, to: 2000, step: 10},
            {key: "makeupCentibels", title: qsTr("Makeup (dB)"), from: 0, to: 2400, step: 50, scale: 100}
        ]},
        {kind: "reverb", title: qsTr("Reverb"), defaults: {mixPercent: 18, decayMillis: 1800, preDelayMillis: 20}, fields: [
            {key: "mixPercent", title: qsTr("Wet mix (%)"), from: 0, to: 100},
            {key: "decayMillis", title: qsTr("Decay (ms)"), from: 100, to: 12000, step: 50},
            {key: "preDelayMillis", title: qsTr("Pre-delay (ms)"), from: 0, to: 200}
        ]},
        {kind: "delay", title: qsTr("Delay"), defaults: {delayMillis: 375, feedbackPercent: 36, mixPercent: 28}, fields: [
            {key: "delayMillis", title: qsTr("Delay time (ms)"), from: 80, to: 2000},
            {key: "feedbackPercent", title: qsTr("Feedback (%)"), from: 0, to: 90},
            {key: "mixPercent", title: qsTr("Wet mix (%)"), from: 0, to: 100}
        ]}
    ]

    function editStrip(key, value) {
        if (!strip) return;
        if (showBuses) workspace.setBusValue(busIndex, key, value);
        else workspace.setTrackValue(trackIndex, key, value);
    }

    function addInsert(index) {
        const type = effectTypes[index];
        const effect = Object.assign({kind: type.kind, enabled: true}, type.defaults);
        if (showBuses && effect.kind === "reverb") effect.mixPercent = 100;
        openInsert = inserts.length;
        editStrip("inserts", inserts.concat(effect));
    }

    function editInsert(index, key, value) {
        const updated = inserts.slice();
        updated[index] = Object.assign({}, updated[index], {[key]: value});
        editStrip("inserts", updated);
    }

    function moveInsert(index, offset) {
        const updated = inserts.slice();
        const [item] = updated.splice(index, 1);
        updated.splice(index + offset, 0, item);
        if (openInsert === index) openInsert = index + offset;
        else if (openInsert === index + offset) openInsert = index;
        editStrip("inserts", updated);
    }

    function removeInsert(index) {
        if (openInsert === index) openInsert = -1;
        else if (openInsert > index) --openInsert;
        editStrip("inserts", inserts.filter((_, position) => position !== index));
    }

    function editSend(index, value) {
        const updated = sends.slice();
        updated[index] = Object.assign({}, updated[index], {gainCentibels: value});
        workspace.setTrackValue(trackIndex, "sends", updated);
    }

    function routeName(id) {
        const bus = workspace.buses.find(bus => bus.id === id);
        return bus ? bus.name : "";
    }

    component Divider: Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: Theme.border
    }

    component Heading: Text {
        Layout.fillWidth: true
        color: Theme.textPrimary
        font.pixelSize: Theme.fontSection
        font.weight: Font.DemiBold
        elide: Text.ElideRight
    }

    component ActionIcon: EchoIconButton {
        focusPolicy: Qt.TabFocus
        buttonSize: 26
    }

    component ValueRow: RowLayout {
        id: row
        required property string label
        required property int minimum
        required property int maximum
        required property int authoredValue
        property int scale: 1
        property int step: 1
        signal committed(int value)
        Layout.fillWidth: true
        spacing: Theme.spaceXs
        Text {
            Layout.fillWidth: true
            text: row.label
            color: Theme.textSecondary
            font.pixelSize: Theme.fontSection
            elide: Text.ElideRight
        }
        EchoValueSpinBox {
            id: numberBox
            Layout.preferredWidth: 104
            Accessible.name: row.label
            from: row.minimum
            to: row.maximum
            value: row.authoredValue
            stepSize: row.step
            textFromValue: (value, locale) => Number(value / row.scale).toLocaleString(locale, "f", row.scale === 1 ? 0 : 1)
            valueFromText: (text, locale) => Math.round(Number.fromLocaleString(locale, text) * row.scale)
            validator: DoubleValidator {
                bottom: row.minimum / row.scale
                top: row.maximum / row.scale
                decimals: row.scale === 1 ? 0 : 1
                notation: DoubleValidator.StandardNotation
                locale: numberBox.locale.name
            }
            onValueModified: row.committed(value)
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.workbenchBarHeight
            Layout.leftMargin: Theme.spaceMd
            Layout.rightMargin: Theme.spaceSm
            Heading { text: qsTr("Mixer") }
            EchoSegmentedControl {
                model: [qsTr("Track"), qsTr("Buses")]
                currentIndex: panel.showBuses ? 1 : 0
                onActivated: index => panel.showBuses = index === 1
            }
        }
        Divider {}
        ScrollView {
            id: scroll
            Layout.fillWidth: true
            Layout.fillHeight: true
            topPadding: Theme.spaceSm
            leftPadding: Theme.spaceMd
            rightPadding: Theme.spaceMd
            bottomPadding: Theme.spaceMd
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ColumnLayout {
                width: scroll.availableWidth
                spacing: Theme.spaceSm
                RowLayout {
                    Layout.fillWidth: true
                    EchoComboBox {
                        objectName: "mixerStripPicker"
                        Layout.fillWidth: true
                        visible: !panel.showBuses || !!panel.strip
                        implicitHeight: Theme.compactControlHeight
                        textRole: "name"
                        model: panel.showBuses ? panel.workspace.buses : panel.workspace.tracks
                        selectionIndex: panel.showBuses ? panel.busIndex : panel.trackIndex
                        Accessible.name: panel.showBuses ? qsTr("Bus") : qsTr("Track")
                        onActivated: index => {
                            if (panel.showBuses) panel.busId = model[index].id;
                            else panel.trackId = model[index].id;
                        }
                    }
                    EchoButton {
                        objectName: "mixerAddBus"
                        visible: panel.showBuses
                        compact: true
                        ghost: !!panel.strip
                        text: qsTr("Add bus")
                        enabled: panel.workspace.buses.length < panel.workspace.busLimit
                        onClicked: panel.busId = panel.workspace.addMixBus()
                    }
                    ActionIcon {
                        visible: panel.showBuses && !!panel.strip
                        source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                        toolTipText: qsTr("Remove bus")
                        onClicked: panel.workspace.removeMixBus(panel.stripId)
                    }
                }
                Text {
                    visible: panel.showBuses && !panel.strip
                    Layout.fillWidth: true
                    text: qsTr("Create a bus to group tracks or receive sends.")
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontMeta
                    wrapMode: Text.WordWrap
                }
                EchoButton {
                    visible: !!panel.strip
                    text: qsTr("Volume automation")
                    compact: true
                    ghost: true
                    onClicked: panel.workspace.openVolumeAutomation(panel.stripId, panel.showBuses)
                }
                ColumnLayout {
                    visible: panel.showBuses && !!panel.strip
                    Layout.fillWidth: true
                    spacing: Theme.spaceXs
                    EchoTextField {
                        Layout.fillWidth: true
                        Accessible.name: qsTr("Bus name")
                        maximumLength: 80
                        text: panel.showBuses && panel.strip ? panel.strip.name : ""
                        onEditingFinished: {
                            if (text.trim()) panel.editStrip("name", text.trim());
                            else text = panel.strip ? panel.strip.name : "";
                        }
                    }
                    ValueRow {
                        label: qsTr("Gain (dB)")
                        scale: 100
                        minimum: -2400
                        maximum: 1200
                        step: 50
                        authoredValue: panel.strip ? panel.strip.gainCentibels || 0 : 0
                        onCommitted: value => panel.editStrip("gainCentibels", value)
                    }
                    ValueRow {
                        label: qsTr("Pan (%)")
                        minimum: -100
                        maximum: 100
                        authoredValue: panel.strip ? panel.strip.panPercent || 0 : 0
                        onCommitted: value => panel.editStrip("panPercent", value)
                    }
                    EchoCheckBox {
                        text: qsTr("Mute bus")
                        checked: panel.strip ? !!panel.strip.muted : false
                        onToggled: value => panel.editStrip("muted", value)
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    visible: !panel.showBuses && !!panel.track
                    Heading { text: qsTr("Output") }
                    EchoComboBox {
                        objectName: "mixerOutput"
                        Layout.preferredWidth: 172
                        implicitHeight: Theme.compactControlHeight
                        Accessible.name: qsTr("Track output")
                        textRole: "name"
                        model: [{id: "", name: qsTr("Master output")}].concat(panel.workspace.buses)
                        selectionIndex: panel.track ? Math.max(0, model.findIndex(bus => bus.id === (panel.track.outputBusId || ""))) : 0
                        onActivated: index => panel.workspace.setTrackOutput(panel.trackIndex, model[index].id)
                    }
                }
                Divider { visible: !!panel.strip }
                RowLayout {
                    Layout.fillWidth: true
                    visible: !!panel.strip
                    Heading { text: qsTr("Inserts") }
                    EchoComboBox {
                        objectName: "mixerAddInsert"
                        Layout.preferredWidth: 144
                        implicitHeight: Theme.compactControlHeight
                        model: [qsTr("Add effect…")].concat(panel.effectTypes.map(type => type.title))
                        selectionIndex: 0
                        enabled: panel.inserts.length < panel.workspace.insertLimit
                        onActivated: index => {
                            if (index > 0) panel.addInsert(index - 1);
                            currentIndex = 0;
                        }
                    }
                }
                Repeater {
                    model: panel.inserts.length
                    delegate: ColumnLayout {
                        id: insertRow
                        required property int index
                        readonly property var effect: panel.inserts[index]
                        readonly property var type: effect ? panel.effectTypes.find(type => type.kind === effect.kind) : null
                        Layout.fillWidth: true
                        spacing: Theme.spaceXs
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 1
                            EchoButton {
                                text: insertRow.type ? insertRow.type.title : ""
                                compact: true
                                ghost: true
                                selected: panel.openInsert === insertRow.index
                                onClicked: panel.openInsert = selected ? -1 : insertRow.index
                            }
                            Item { Layout.fillWidth: true }
                            EchoCheckBox {
                                Accessible.name: qsTr("Enable effect")
                                checked: insertRow.effect ? insertRow.effect.enabled : false
                                onToggled: value => panel.editInsert(insertRow.index, "enabled", value)
                            }
                            ActionIcon {
                                source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                                rotation: 180
                                toolTipText: qsTr("Move effect up")
                                enabled: insertRow.index > 0
                                onClicked: panel.moveInsert(insertRow.index, -1)
                            }
                            ActionIcon {
                                source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                                toolTipText: qsTr("Move effect down")
                                enabled: insertRow.index + 1 < panel.inserts.length
                                onClicked: panel.moveInsert(insertRow.index, 1)
                            }
                            ActionIcon {
                                source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                                toolTipText: qsTr("Remove effect")
                                onClicked: panel.removeInsert(insertRow.index)
                            }
                        }
                        Repeater {
                            model: panel.openInsert === insertRow.index && insertRow.type ? insertRow.type.fields : []
                            delegate: ValueRow {
                                required property var modelData
                                label: modelData.title
                                minimum: modelData.from
                                maximum: modelData.to
                                step: modelData.step || 1
                                scale: modelData.scale || 1
                                authoredValue: insertRow.effect ? insertRow.effect[modelData.key] : 0
                                onCommitted: value => panel.editInsert(insertRow.index, modelData.key, value)
                            }
                        }
                        Divider {}
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    visible: !panel.showBuses && !!panel.track
                    Heading { text: qsTr("Post-fader sends") }
                    EchoComboBox {
                        objectName: "mixerAddSend"
                        Layout.preferredWidth: 144
                        implicitHeight: Theme.compactControlHeight
                        model: [qsTr("Add send…")].concat(panel.sendTargets.map(bus => bus.name))
                        selectionIndex: 0
                        enabled: panel.sendTargets.length > 0
                        onActivated: index => {
                            if (index > 0)
                                panel.workspace.setTrackValue(panel.trackIndex, "sends",
                                    panel.sends.concat({busId: panel.sendTargets[index - 1].id, gainCentibels: -1200}));
                            currentIndex = 0;
                        }
                    }
                }
                Repeater {
                    model: panel.showBuses ? 0 : panel.sends.length
                    delegate: RowLayout {
                        id: sendRow
                        required property int index
                        readonly property var send: panel.sends[index]
                        Layout.fillWidth: true
                        spacing: Theme.spaceXs
                        ValueRow {
                            label: sendRow.send ? panel.routeName(sendRow.send.busId) : ""
                            scale: 100
                            minimum: -6000
                            maximum: 0
                            step: 50
                            authoredValue: sendRow.send ? sendRow.send.gainCentibels : -1200
                            onCommitted: value => panel.editSend(sendRow.index, value)
                        }
                        Text { text: "dB"; color: Theme.textMuted; font.pixelSize: Theme.fontMeta }
                        ActionIcon {
                            source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                            toolTipText: qsTr("Remove send")
                            onClicked: panel.workspace.setTrackValue(panel.trackIndex, "sends",
                                panel.sends.filter((_, index) => index !== sendRow.index))
                        }
                    }
                }
            }
        }
    }
}
