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
    property bool loudnessOpen: false
    readonly property int loudnessTarget: loudness.target
    readonly property int trackIndex: Math.max(0, workspace.tracks.findIndex(track => track.id === trackId))
    readonly property int busIndex: Math.max(0, workspace.buses.findIndex(bus => bus.id === busId))
    readonly property var track: workspace.tracks[trackIndex] || null
    readonly property var strip: showBuses ? workspace.buses[busIndex] || null : track
    readonly property string stripId: strip ? strip.id : ""
    readonly property var inserts: strip ? strip.inserts || [] : []
    readonly property var sends: track ? track.sends || [] : []
    readonly property var sendTargets: track ? workspace.buses.filter(bus =>
        bus.id !== track.outputBusId && !sends.some(send => send.busId === bus.id)) : []
    readonly property var sidechainTracks: [{id: "", name: qsTr("Choose a key track")}].concat(
        workspace.tracks.filter(track => showBuses || track.id !== stripId))
    color: Theme.panelRaised
    onStripIdChanged: {
        openInsert = -1;
        effectPicker?.close();
        scroll?.resetScroll();
    }
    onOpenInsertChanged: if (workspace.insertAuditionActive && workspace.insertAuditionIndex !== openInsert)
        workspace.stopInsertAudition()
    onVisibleChanged: if (!visible) {
        effectPicker.close();
        if (workspace.insertAuditionActive) workspace.stopInsertAudition();
    }

    readonly property bool canAddEffect: enabled && !!strip && inserts.length < workspace.insertLimit

    readonly property var effectTypes: [
        {kind: "high_pass", title: qsTr("High-pass filter"), summary: qsTr("Remove rumble and low-frequency buildup."),
            categoryId: "tone", categoryTitle: qsTr("Tone"), icon: "high-pass", keywords: "hpf low cut",
            defaults: {cutoffHertz: 80}, fields: [
            {key: "cutoffHertz", title: qsTr("Cutoff (Hz)"), from: 20, to: 240}
        ]},
        {kind: "low_pass", title: qsTr("Low-pass filter"), summary: qsTr("Soften highs for distance, walls and muffled sound."),
            categoryId: "tone", categoryTitle: qsTr("Tone"), icon: "filter", keywords: "lpf high cut lowpass occlusion",
            defaults: {cutoffHertz: 2400}, fields: [
            {key: "cutoffHertz", title: qsTr("Cutoff (Hz)"), from: 20, to: 20000, step: 10}
        ]},
        {kind: "equalizer", title: qsTr("Equalizer"), summary: qsTr("Shape lows, mids and highs in the mix."),
            categoryId: "tone", categoryTitle: qsTr("Tone"), icon: "equalizer", keywords: "eq",
            defaults: {lowCentibels: 0, midCentibels: 0, midHertz: 1000, highCentibels: 0}, fields: [
            {key: "lowCentibels", title: qsTr("Low shelf (dB)"), from: -1200, to: 1200, step: 50, scale: 100},
            {key: "midCentibels", title: qsTr("Mid gain (dB)"), from: -1200, to: 1200, step: 50, scale: 100},
            {key: "midHertz", title: qsTr("Mid frequency (Hz)"), from: 20, to: 20000, step: 10},
            {key: "highCentibels", title: qsTr("High shelf (dB)"), from: -1200, to: 1200, step: 50, scale: 100}
        ]},
        {kind: "dynamic_eq", title: qsTr("Dynamic EQ"), summary: qsTr("Cut or boost a band when it crosses the threshold."),
            categoryId: "tone", categoryTitle: qsTr("Tone"), icon: "equalizer", keywords: "dynamic equalizer de-resonance harshness",
            defaults: {frequencyHertz: 3000, qHundredths: 150, thresholdCentibels: -2600,
                rangeCentibels: -450, attackMillis: 18, releaseMillis: 160}, fields: [
            {key: "frequencyHertz", title: qsTr("Frequency (Hz)"), from: 40, to: 16000, step: 10, logarithmic: true},
            {key: "qHundredths", title: qsTr("Bandwidth (Q)"), from: 40, to: 800, step: 5, scale: 100, decimals: 2},
            {key: "thresholdCentibels", title: qsTr("Threshold (dB)"), from: -6000, to: 0, step: 50, scale: 100},
            {key: "rangeCentibels", title: qsTr("Band range (dB)"), from: -1200, to: 1200, step: 50, scale: 100},
            {key: "attackMillis", title: qsTr("Attack (ms)"), from: 1, to: 200},
            {key: "releaseMillis", title: qsTr("Release (ms)"), from: 20, to: 2000, step: 10}
        ]},
        {kind: "compressor", title: qsTr("Compressor"), summary: qsTr("Even out level changes in a track or bus."),
            categoryId: "dynamics", categoryTitle: qsTr("Dynamics"), icon: "dynamics", keywords: "compression",
            defaults: {thresholdCentibels: -1800, ratioTenths: 30, attackMillis: 10, releaseMillis: 120, makeupCentibels: 0}, fields: [
            {key: "thresholdCentibels", title: qsTr("Threshold (dB)"), from: -6000, to: 0, step: 50, scale: 100},
            {key: "ratioTenths", title: qsTr("Ratio"), from: 10, to: 200, scale: 10},
            {key: "attackMillis", title: qsTr("Attack (ms)"), from: 1, to: 200},
            {key: "releaseMillis", title: qsTr("Release (ms)"), from: 20, to: 2000, step: 10},
            {key: "makeupCentibels", title: qsTr("Makeup (dB)"), from: 0, to: 2400, step: 50, scale: 100}
        ]},
        {kind: "sidechain_compressor", title: qsTr("Sidechain compressor"), summary: qsTr("Make room for dialogue by ducking music from a key track."),
            categoryId: "dynamics", categoryTitle: qsTr("Dynamics"), icon: "dynamics", keywords: "side chain ducking speech voice-over music",
            defaults: {thresholdCentibels: -3000, ratioTenths: 30, attackMillis: 25,
                holdMillis: 140, releaseMillis: 320, reductionCentibels: 600}, fields: [
            {key: "thresholdCentibels", title: qsTr("Threshold (dB)"), from: -6000, to: 0, step: 50, scale: 100},
            {key: "ratioTenths", title: qsTr("Ratio"), from: 10, to: 200, scale: 10},
            {key: "reductionCentibels", title: qsTr("Max reduction (dB)"), from: 0, to: 1800, step: 50, scale: 100},
            {key: "attackMillis", title: qsTr("Attack (ms)"), from: 1, to: 200},
            {key: "holdMillis", title: qsTr("Hold (ms)"), from: 0, to: 500, step: 10},
            {key: "releaseMillis", title: qsTr("Release (ms)"), from: 20, to: 2000, step: 10}
        ]},
        {kind: "de_esser", title: qsTr("De-esser"), summary: qsTr("Tame sibilance while preserving the lower frequencies."),
            categoryId: "dynamics", categoryTitle: qsTr("Dynamics"), icon: "dynamics", keywords: "deesser de-ess voice speech",
            defaults: {frequencyHertz: 6500, thresholdCentibels: -2400, reductionCentibels: 600}, fields: [
            {key: "frequencyHertz", title: qsTr("Frequency (Hz)"), from: 3000, to: 12000, step: 100},
            {key: "thresholdCentibels", title: qsTr("Threshold (dB)"), from: -6000, to: 0, step: 50, scale: 100},
            {key: "reductionCentibels", title: qsTr("Max reduction (dB)"), from: 0, to: 1800, step: 50, scale: 100}
        ]},
        {kind: "reverb", title: qsTr("Reverb"), summary: qsTr("Place sound in a room or on a shared return."),
            categoryId: "space", categoryTitle: qsTr("Space"), icon: "waveform", keywords: "room hall reverb",
            defaults: {mixPercent: 18, decayMillis: 1800, preDelayMillis: 20}, fields: [
            {key: "mixPercent", title: qsTr("Wet mix (%)"), from: 0, to: 100},
            {key: "decayMillis", title: qsTr("Decay (ms)"), from: 100, to: 12000, step: 50},
            {key: "preDelayMillis", title: qsTr("Pre-delay (ms)"), from: 0, to: 200}
        ]},
        {kind: "delay", title: qsTr("Delay"), summary: qsTr("Add timed repeats with adjustable feedback."),
            categoryId: "space", categoryTitle: qsTr("Space"), icon: "clock", keywords: "echo slapback",
            defaults: {delayMillis: 375, feedbackPercent: 36, mixPercent: 28}, fields: [
            {key: "delayMillis", title: qsTr("Delay time (ms)"), from: 80, to: 2000},
            {key: "feedbackPercent", title: qsTr("Feedback (%)"), from: 0, to: 90},
            {key: "mixPercent", title: qsTr("Wet mix (%)"), from: 0, to: 100}
        ]}
    ]

    readonly property var effectCatalog: effectTypes.map(type => ({
        effectId: type.kind,
        title: type.title,
        summary: type.summary,
        categoryId: type.categoryId,
        categoryTitle: type.categoryTitle,
        iconSource: "qrc:/EchoDesktop/icons/" + type.icon + ".svg",
        keywords: type.keywords
    }))

    function editStrip(key, value) {
        if (!strip) return;
        if (showBuses) workspace.setBusValue(busIndex, key, value);
        else workspace.setTrackValue(trackIndex, key, value);
    }

    function addInsert(kind: string): void {
        const type = effectTypes.find(item => item.kind === kind);
        if (!canAddEffect || !type)
            return;
        const effect = Object.assign({kind: type.kind, enabled: true}, type.defaults);
        if (showBuses && effect.kind === "reverb") effect.mixPercent = 100;
        openInsert = inserts.length;
        editStrip("inserts", inserts.concat(effect));
        Qt.callLater(() => scroll.reveal(effectChain, effectsRepeater.itemAt(openInsert)));
    }

    function showEffectChain(): void {
        scroll.reveal(effectChain, null);
        if (canAddEffect && inserts.length === 0)
            effectPicker.presentFrom(addEffect);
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

    EffectCatalogPopup {
        id: effectPicker
        effectModel: panel.effectCatalog
        targetTitle: panel.strip ? (panel.showBuses ? qsTr("Bus · %1") : qsTr("Track · %1")).arg(panel.strip.name) : ""
        onEffectAddRequested: kind => panel.addInsert(kind)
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
        property int decimals: scale === 1 ? 0 : 1
        property int step: 1
        property bool hasFader: false
        property string faderName: ""
        property bool compactLabel: false
        property bool logarithmic: false
        signal committed(int value)
        signal previewed(int value)
        Layout.fillWidth: true
        spacing: Theme.spaceXs
        function sliderValue(value: real): real {
            return logarithmic ? 1000 * Math.log(value / minimum) / Math.log(maximum / minimum) : value;
        }
        function parameterValue(value: real): int {
            if (!logarithmic) return Math.round(value);
            const hz = minimum * Math.pow(maximum / minimum, value / 1000);
            return Math.max(minimum, Math.min(maximum, Math.round(hz / step) * step));
        }
        Text {
            Layout.fillWidth: !row.hasFader
            Layout.preferredWidth: row.compactLabel ? 88 : -1
            text: row.label
            color: Theme.textSecondary
            font.pixelSize: Theme.fontSection
            elide: Text.ElideRight
        }
        EchoParameterSlider {
            id: fader
            objectName: row.faderName
            visible: row.hasFader
            Layout.fillWidth: true
            accessibleName: row.label
            from: row.logarithmic ? 0 : row.minimum
            to: row.logarithmic ? 1000 : row.maximum
            stepSize: row.logarithmic ? 1 : row.step
            value: row.sliderValue(row.authoredValue)
            valueWidth: 0
            showNeutralMarker: true
            neutralValue: 0
            property bool dragging: false
            onGestureStarted: dragging = true
            onGestureFinished: {
                dragging = false;
                row.committed(row.parameterValue(value));
            }
            onEdited: value => {
                if (dragging)
                    row.previewed(row.parameterValue(value));
                else
                    row.committed(row.parameterValue(value));
            }
        }
        EchoValueSpinBox {
            id: numberBox
            objectName: row.objectName ? row.objectName + "-value" : ""
            Layout.preferredWidth: 104
            Accessible.name: row.label
            from: row.minimum
            to: row.maximum
            value: fader.dragging ? row.parameterValue(fader.value) : row.authoredValue
            stepSize: row.step
            textFromValue: (value, locale) => Number(value / row.scale).toLocaleString(locale, "f", row.decimals)
            valueFromText: (text, locale) => Math.round(Number.fromLocaleString(locale, text) * row.scale)
            validator: DoubleValidator {
                bottom: row.minimum / row.scale
                top: row.maximum / row.scale
                decimals: row.decimals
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
            EchoButton {
                objectName: "mixerLoudnessToggle"
                compact: true
                ghost: true
                text: qsTr("Loudness")
                selected: panel.loudnessOpen
                onClicked: panel.loudnessOpen = !panel.loudnessOpen
            }
            EchoSegmentedControl {
                model: [qsTr("Track"), qsTr("Buses")]
                currentIndex: panel.showBuses ? 1 : 0
                onActivated: index => panel.showBuses = index === 1
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.spaceMd
            Layout.rightMargin: Theme.spaceMd
            Layout.bottomMargin: Theme.spaceSm
            spacing: Theme.spaceXs

            EchoComboBox {
                objectName: "mixerStripPicker"
                Layout.fillWidth: true
                visible: !!panel.strip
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

            EchoIconButton {
                objectName: "mixerAddBus"
                visible: panel.showBuses
                source: "qrc:/EchoDesktop/icons/plus.svg"
                text: qsTr("Add bus")
                toolTipText: text
                showLabel: !panel.strip
                primary: !panel.strip
                focusPolicy: Qt.TabFocus
                enabled: panel.workspace.buses.length < panel.workspace.busLimit
                onClicked: {
                    const busId = panel.workspace.addMixBus();
                    if (busId)
                        panel.busId = busId;
                }
            }

            EchoIconButton {
                id: addEffect
                objectName: "mixerAddInsert"
                visible: !!panel.strip
                enabled: panel.canAddEffect
                source: "qrc:/EchoDesktop/icons/plus.svg"
                text: qsTr("Add effect")
                toolTipText: text
                showLabel: true
                primary: true
                focusPolicy: Qt.TabFocus
                onClicked: effectPicker.presentFrom(addEffect)
            }
        }

        Divider {}

        AssemblyLoudnessPanel {
            id: loudness
            visible: panel.visible && panel.loudnessOpen
            Layout.fillWidth: true
            Layout.margins: Theme.spaceSm
            reading: panel.workspace.mixMeterPlayer?.assemblyLoudness
            busIndex: panel.showBuses && panel.strip ? panel.busIndex : -1
            busName: panel.strip?.name || ""
            onResetRequested: panel.workspace.syncMixLoudness(true)
        }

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

            function resetScroll(): void {
                if (contentItem)
                    contentItem.contentY = contentItem.originY;
            }

            function reveal(section: Item, selected: Item): void {
                const area = contentItem;
                const item = selected || section;
                const y = item.mapToItem(area.contentItem, 0, 0).y;
                if (selected && y >= area.contentY && y + item.height <= area.contentY + area.height)
                    return;
                area.contentY = Math.max(area.originY,
                    Math.min(y - Theme.spaceXs, area.originY + area.contentHeight - area.height));
            }

            ColumnLayout {
                width: scroll.availableWidth
                spacing: Theme.spaceSm

                Text {
                    visible: panel.showBuses && !panel.strip
                    Layout.fillWidth: true
                    text: qsTr("Create a bus to group tracks or receive sends.")
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontBody
                    wrapMode: Text.WordWrap
                }

                ValueRow {
                    visible: !!panel.strip
                    label: qsTr("Gain (dB)")
                    scale: 100
                    minimum: -2400
                    maximum: 1200
                    step: 50
                    hasFader: true
                    faderName: panel.showBuses ? "busGain" : "mixerTrackGain"
                    authoredValue: panel.strip ? panel.strip.gainCentibels || 0 : 0
                    onPreviewed: value => panel.workspace.previewFaderGain(panel.stripId, panel.showBuses, value)
                    onCommitted: value => panel.editStrip("gainCentibels", value)
                }

                ValueRow {
                    visible: !!panel.strip
                    label: qsTr("Pan (%)")
                    minimum: -100
                    maximum: 100
                    authoredValue: panel.strip ? panel.strip.panPercent || 0 : 0
                    onCommitted: value => panel.editStrip("panPercent", value)
                }

                RowLayout {
                    visible: !!panel.strip
                    Layout.fillWidth: true
                    spacing: Theme.spaceSm
                    EchoCheckBox {
                        text: panel.showBuses ? qsTr("Mute bus") : qsTr("Mute track")
                        checked: panel.strip ? !!panel.strip.muted : false
                        onToggled: value => panel.editStrip("muted", value)
                    }
                    EchoCheckBox {
                        visible: !panel.showBuses
                        text: qsTr("Solo track")
                        checked: panel.track ? !!panel.track.solo : false
                        onToggled: value => panel.editStrip("solo", value)
                    }
                    Item { Layout.fillWidth: true }
                    ActionIcon {
                        source: "qrc:/EchoDesktop/icons/fade-equal-power.svg"
                        toolTipText: qsTr("Volume automation")
                        onClicked: panel.workspace.openVolumeAutomation(panel.stripId, panel.showBuses)
                    }
                }

                Divider { visible: !!panel.strip }

                ColumnLayout {
                    id: effectChain
                    objectName: "mixerEffectChain"
                    visible: !!panel.strip
                    Layout.fillWidth: true
                    spacing: Theme.spaceXs

                    RowLayout {
                        Layout.fillWidth: true
                        Heading { text: qsTr("Inserts") }
                        Text {
                            text: panel.inserts.length + " / " + panel.workspace.insertLimit
                            Accessible.name: qsTr("%1 of %2 effect slots used").arg(panel.inserts.length).arg(panel.workspace.insertLimit)
                            color: panel.canAddEffect ? Theme.textMuted : Theme.textSecondary
                            font.pixelSize: Theme.fontMeta
                        }
                    }

                    Text {
                        visible: panel.inserts.length === 0
                        Layout.fillWidth: true
                        text: qsTr("No insert effects.")
                        color: Theme.textSecondary
                        font.pixelSize: Theme.fontSection
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        id: effectsRepeater
                        model: panel.inserts.length
                        delegate: Rectangle {
                            id: insertRow
                            required property int index
                            readonly property var effect: panel.inserts[index]
                            readonly property var type: effect ? panel.effectTypes.find(type => type.kind === effect.kind) : null
                            readonly property bool expanded: panel.openInsert === index && !!type
                            readonly property bool sidechain: effect?.kind === "sidechain_compressor"
                            readonly property bool liveDynamics: sidechain || effect?.kind === "dynamic_eq"
                            readonly property int keySelection: sidechain
                                ? Math.max(0, panel.sidechainTracks.findIndex(track => track.id === effect.keyTrackId)) : 0
                            readonly property bool comparing: panel.workspace.insertAuditionActive
                                && panel.workspace.insertAuditionIndex === index
                            objectName: "mixerInsert-" + index
                            Layout.fillWidth: true
                            implicitHeight: card.implicitHeight + 2 * Theme.spaceXs
                            radius: Theme.panelRadius
                            color: expanded ? Theme.panelRaised : Theme.surfaceSubtle
                            border.color: expanded ? Theme.borderStrong : Theme.border

                            ColumnLayout {
                                id: card
                                anchors.fill: parent
                                anchors.margins: Theme.spaceXs
                                spacing: Theme.spaceXs

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spaceXs

                                    EchoIconButton {
                                        id: insertTitle
                                        Layout.fillWidth: true
                                        objectName: "mixerInsertEdit-" + insertRow.index
                                        source: insertRow.type ? "qrc:/EchoDesktop/icons/" + insertRow.type.icon + ".svg" : "qrc:/EchoDesktop/icons/equalizer.svg"
                                        text: insertRow.type ? insertRow.type.title : qsTr("Unavailable effect")
                                        toolTipText: qsTr("Edit %1…").arg(text)
                                        showLabel: true
                                        selected: insertRow.expanded
                                        buttonSize: Theme.compactControlHeight
                                        focusPolicy: Qt.TabFocus
                                        enabled: !!insertRow.type
                                        contentItem: RowLayout {
                                            spacing: Theme.spaceXs
                                            EchoIcon {
                                                source: insertTitle.source
                                                size: 15
                                                color: Theme.controlIconInk
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: insertTitle.text
                                                color: insertTitle.enabled ? Theme.textPrimary : Theme.textMuted
                                                font: insertTitle.font
                                                elide: Text.ElideRight
                                            }
                                            EchoIcon {
                                                source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                                                size: 12
                                                rotation: insertRow.expanded ? 180 : 0
                                                color: Theme.textMuted
                                            }
                                        }
                                        onClicked: {
                                            panel.openInsert = insertRow.expanded ? -1 : insertRow.index;
                                            if (panel.openInsert >= 0)
                                                Qt.callLater(() => scroll.reveal(effectChain, insertRow));
                                        }
                                    }

                                    EchoSwitch {
                                        objectName: "mixerInsertEnabled-" + insertRow.index
                                        accessibleName: checked ? qsTr("Bypass effect") : qsTr("Enable effect")
                                        toolTipText: accessibleName
                                        checked: !!insertRow.effect?.enabled
                                        onToggled: value => panel.editInsert(insertRow.index, "enabled", value)
                                    }

                                    ActionIcon {
                                        id: insertActions
                                        source: "qrc:/EchoDesktop/icons/more-horizontal.svg"
                                        toolTipText: qsTr("Effect actions")
                                        selected: insertMenu.opened
                                        onClicked: insertMenu.popupBelow(insertActions, true)

                                        EchoMenu {
                                            id: insertMenu
                                            EchoMenuItem {
                                                text: qsTr("Move effect up")
                                                enabled: insertRow.index > 0
                                                onTriggered: panel.moveInsert(insertRow.index, -1)
                                            }
                                            EchoMenuItem {
                                                text: qsTr("Move effect down")
                                                enabled: insertRow.index + 1 < panel.inserts.length
                                                onTriggered: panel.moveInsert(insertRow.index, 1)
                                            }
                                            EchoMenuSeparator {}
                                            EchoMenuItem {
                                                text: qsTr("Remove effect")
                                                destructive: true
                                                icon.source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                                                onTriggered: panel.removeInsert(insertRow.index)
                                            }
                                        }
                                    }
                                }

                                RowLayout {
                                    visible: insertRow.expanded && insertRow.sidechain
                                    Layout.fillWidth: true
                                    Heading { text: qsTr("Key track") }
                                    EchoComboBox {
                                        objectName: "mixerInsertKeyTrack-" + insertRow.index
                                        Layout.preferredWidth: 164
                                        implicitHeight: Theme.compactControlHeight
                                        textRole: "name"
                                        model: panel.sidechainTracks
                                        selectionIndex: insertRow.keySelection
                                        Accessible.name: qsTr("Key track")
                                        onActivated: index => panel.editInsert(insertRow.index, "keyTrackId", model[index].id || null)
                                    }
                                }
                                Text {
                                    visible: insertRow.expanded && insertRow.sidechain
                                    Layout.fillWidth: true
                                    text: insertRow.keySelection === 0 ? qsTr("Choose a key track to start compression.")
                                        : qsTr("Uses clip audio before the key track’s effects, fader and mute.")
                                    wrapMode: Text.WordWrap
                                    font.pixelSize: Theme.fontMeta
                                    color: Theme.textSecondary
                                }

                                RowLayout {
                                    visible: insertRow.expanded
                                    enabled: !!insertRow.effect?.enabled && (!insertRow.sidechain || insertRow.keySelection > 0)
                                    Layout.fillWidth: true
                                    spacing: Theme.spaceXs
                                    EchoButton {
                                        objectName: "mixerInsertAuditionA-" + insertRow.index
                                        Layout.fillWidth: true
                                        compact: true
                                        ghost: true
                                        text: qsTr("A · Bypassed")
                                        Accessible.description: qsTr("Play the full mix with this effect bypassed")
                                        selected: insertRow.comparing && panel.workspace.insertAuditionRole === "original"
                                        onClicked: panel.workspace.auditionInsert("original", panel.showBuses, panel.stripId, insertRow.index)
                                    }
                                    EchoButton {
                                        objectName: "mixerInsertAuditionB-" + insertRow.index
                                        Layout.fillWidth: true
                                        compact: true
                                        ghost: true
                                        text: qsTr("B · Enabled")
                                        Accessible.description: qsTr("Play the full mix with this effect enabled")
                                        selected: insertRow.comparing && panel.workspace.insertAuditionRole === "candidate"
                                        onClicked: panel.workspace.auditionInsert("candidate", panel.showBuses, panel.stripId, insertRow.index)
                                    }
                                    ActionIcon {
                                        objectName: "mixerInsertAuditionStop-" + insertRow.index
                                        visible: insertRow.comparing
                                        source: "qrc:/EchoDesktop/icons/stop.svg"
                                        toolTipText: qsTr("Stop comparison")
                                        onClicked: panel.workspace.stopInsertAudition()
                                    }
                                }
                                Text {
                                    visible: insertRow.expanded && insertRow.comparing && panel.workspace.insertAuditionPreparing
                                    Layout.fillWidth: true
                                    text: qsTr("Preparing comparison…")
                                    font.pixelSize: Theme.fontMeta
                                    color: Theme.textSecondary
                                }

                                RowLayout {
                                    visible: insertRow.expanded && insertRow.comparing
                                    Layout.fillWidth: true
                                    readonly property var match: panel.workspace.insertLoudnessMatch || ({})
                                    id: matchRow
                                    EchoButton {
                                        objectName: "mixerMatchLoudness-" + insertRow.index
                                        compact: true
                                        ghost: true
                                        text: qsTr("Match loudness")
                                        selected: !!matchRow.match.measuring || !!matchRow.match.available
                                        enabled: selected || !!panel.workspace.canMatchInsertLoudness
                                        onClicked: panel.workspace.toggleInsertLoudnessMatch()
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        color: Theme.textSecondary
                                        font.pixelSize: Theme.fontMeta
                                        wrapMode: Text.WordWrap
                                        text: {
                                            const match = matchRow.match;
                                            if (match.measuring) return qsTr("Measuring the same interval…");
                                            if (match.available === false) return qsTr("This interval could not be matched.");
                                            if (!match.available) return "";
                                            const a = panel.workspace.insertAuditionFirstIsA ? match.firstTrimDb : match.alternateTrimDb;
                                            const b = panel.workspace.insertAuditionFirstIsA ? match.alternateTrimDb : match.firstTrimDb;
                                            return qsTr("Audition trim · A %1 dB · B %2 dB").arg(a.toFixed(1)).arg(b.toFixed(1));
                                        }
                                    }
                                }

                                RowLayout {
                                    id: dynamicsMeter
                                    objectName: "mixerInsertMeter-" + insertRow.index
                                    visible: insertRow.expanded && insertRow.liveDynamics
                                    Layout.fillWidth: true
                                    spacing: Theme.spaceXs
                                    property var gain: undefined
                                    readonly property var playback: panel.workspace.mixMeterPlayer
                                    readonly property bool metering: visible && !!playback?.playing
                                    readonly property bool auditionBypassed: insertRow.comparing
                                        && panel.workspace.insertAuditionRole === "original"
                                    function refresh(): void {
                                        const transport = playback;
                                        gain = !visible || !transport?.playing ? undefined
                                            : auditionBypassed ? 0
                                            : transport.assemblyDynamicsGainDb(panel.showBuses,
                                                panel.showBuses ? panel.busIndex : panel.trackIndex, insertRow.index);
                                    }
                                    onAuditionBypassedChanged: refresh()
                                    onPlaybackChanged: refresh()
                                    onMeteringChanged: refresh()
                                    Timer { interval: 40; repeat: true; running: dynamicsMeter.metering; onTriggered: dynamicsMeter.refresh() }
                                    Text {
                                        text: qsTr("Gain change")
                                        font.pixelSize: Theme.fontSection
                                        color: Theme.textSecondary
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: 4
                                        radius: 2
                                        color: Theme.track
                                        Rectangle {
                                            readonly property real fraction: Math.min(1, Math.abs(dynamicsMeter.gain || 0) / 18.0)
                                            width: parent.width * 0.5 * fraction
                                            height: parent.height
                                            x: dynamicsMeter.gain < 0 ? parent.width / 2 - width : parent.width / 2
                                            radius: 2
                                            color: Theme.accent
                                        }
                                        Rectangle {
                                            anchors.centerIn: parent
                                            width: 1
                                            height: 8
                                            color: Theme.textMuted
                                        }
                                    }
                                    Text {
                                        Layout.preferredWidth: 66
                                        horizontalAlignment: Text.AlignRight
                                        text: dynamicsMeter.gain === undefined || dynamicsMeter.gain === null ? "—"
                                            : (dynamicsMeter.gain > 0.05 ? "+" : "") + dynamicsMeter.gain.toFixed(1) + " dB"
                                        font.family: "Menlo"
                                        font.pixelSize: Theme.fontSection
                                        color: Theme.textPrimary
                                    }
                                }

                                Repeater {
                                    model: insertRow.expanded ? insertRow.type.fields : []
                                    delegate: ValueRow {
                                        required property var modelData
                                        objectName: "mixerInsert-" + insertRow.index + "-" + modelData.key
                                        label: modelData.title
                                        minimum: modelData.from
                                        maximum: modelData.to
                                        step: modelData.step || 1
                                        scale: modelData.scale || 1
                                        decimals: modelData.decimals ?? (scale === 1 ? 0 : 1)
                                        authoredValue: insertRow.effect?.[modelData.key] ?? minimum
                                        hasFader: insertRow.liveDynamics
                                        compactLabel: hasFader
                                        logarithmic: !!modelData.logarithmic
                                        faderName: objectName + "-fader"
                                        enabled: !hasFader || !panel.workspace.insertAuditionSwitching
                                        onPreviewed: value => panel.workspace.previewDynamicsInsert(panel.showBuses,
                                            panel.stripId, insertRow.index, Object.assign({}, insertRow.effect, {[modelData.key]: value}))
                                        onCommitted: value => {
                                            if (insertRow.liveDynamics)
                                                panel.workspace.editDynamicsInsert(panel.showBuses, panel.stripId,
                                                    insertRow.index, Object.assign({}, insertRow.effect, {[modelData.key]: value}));
                                            else
                                                panel.editInsert(insertRow.index, modelData.key, value);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Divider { visible: !!panel.strip }

                RowLayout {
                    Layout.fillWidth: true
                    visible: panel.showBuses && !!panel.strip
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
                    ActionIcon {
                        source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                        toolTipText: qsTr("Remove bus")
                        onClicked: panel.workspace.removeMixBus(panel.stripId)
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
