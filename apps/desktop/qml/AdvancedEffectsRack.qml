//! Docked clip controls and signal chain, with room for detailed effect editors.

pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop

Item {
    id: rack

    required property var draft
    required property var meterSource
    required property var analyzer
    required property string sourcePath
    required property string analysisKey
    property bool hasTimeSelection: false
    property int selectionStartMillis: 0
    property int selectionEndMillis: 0

    property string selectedNodeId: "clip"
    readonly property int currentKind: effectKind(selectedNodeId)
    readonly property int preferredParameterWidth: currentKind === 0 ? Theme.editorControlTrackWidth * 3 - Theme.editorPanelGap * 2 : currentKind === 1 ? 800 : currentKind === 2 ? 740 : currentKind === 3 ? Theme.editorSectionColumnWidth * 2 + Theme.editorPanelGap * 4 : currentKind === 4 ? Theme.editorSectionColumnWidth * 2 + Theme.editorPanelGap * 2 : currentKind >= 8 ? 780 : Theme.editorControlTrackWidth * 2 + Theme.editorPanelGap * 2
    readonly property int preferredParameterHeight: currentKind >= 8 ? 342 : currentKind === 1 ? 320 : currentKind === 4 ? 340 : 310

    implicitHeight: 320

    function runAnalysis(): void {
        selectedNodeId = "master";
        inspectorTabs.currentIndex = 1;
        masterPanel.runAnalysis();
    }

    onVisibleChanged: {
        if (!visible) {
            effectDetails.close();
            catalogPopup.close();
        }
    }

    function nodeTitle(kind: int): string {
        if (kind === 0)
            return qsTr("Restore");
        if (kind === 1)
            return qsTr("Equalizer");
        if (kind === 2)
            return qsTr("Dynamics");
        if (kind === 3)
            return qsTr("Space");
        if (kind === 5)
            return qsTr("De-hum");
        if (kind === 6)
            return qsTr("De-click");
        if (kind === 7)
            return qsTr("Channel repair");
        if (kind === 8)
            return qsTr("Scene VFX");
        if (kind === 9)
            return qsTr("Delay VFX");
        if (kind === 10)
            return qsTr("Modulation VFX");
        if (kind === 11)
            return qsTr("Transform VFX");
        if (kind === 12)
            return qsTr("Digital Degrade");
        if (kind === 13)
            return qsTr("Drive");
        if (kind === 14)
            return qsTr("Rotary");
        if (kind === 15)
            return qsTr("Freeze");
        if (kind === 16)
            return qsTr("Granular");
        if (kind === 17)
            return qsTr("Tape");
        if (kind === 18)
            return qsTr("Pitch");
        if (kind === 19)
            return qsTr("Auto-Wah");
        if (kind === 20)
            return qsTr("Stereo");
        if (kind === 21)
            return qsTr("Beat Repeat");
        return qsTr("Master");
    }

    function nodeSummary(kind: int): string {
        if (kind === 0)
            return qsTr("De-plosive · Noise reduction · De-esser");
        if (kind === 1)
            return qsTr("6-band parametric");
        if (kind === 2)
            return qsTr("Stereo compressor");
        if (kind === 3)
            return qsTr("Room · Hall · Plate · Spring");
        if (kind === 5)
            return qsTr("Mains hum and harmonics");
        if (kind === 6)
            return qsTr("Short impulse repair");
        if (kind === 7)
            return qsTr("Polarity · Routing · Balance · Mono");
        if (kind === 8)
            return qsTr("Telephone · Radio · Intercom · Scene filters");
        if (kind === 9)
            return qsTr("Slapback · Echo");
        if (kind === 10)
            return qsTr("Chorus · Flanger · Phaser · Tremolo");
        if (kind === 11)
            return qsTr("Robot · Monster · Tiny · Giant · Ghost");
        if (kind === 12)
            return qsTr("Bitcrusher · Sample-rate reduction · Lo-Fi");
        if (kind === 13)
            return qsTr("Soft clip · Overdrive · Fuzz");
        if (kind === 14)
            return qsTr("Slow · Fast · Brake motion");
        if (kind === 15)
            return qsTr("Source-anchored spectral hold");
        if (kind === 16)
            return qsTr("Deterministic grain texture");
        if (kind === 17)
            return qsTr("Saturation · Wow & flutter · Dropout");
        if (kind === 18)
            return qsTr("Pitch shift · Harmony · Formant colour");
        if (kind === 19)
            return qsTr("Envelope-following resonant filter");
        if (kind === 20)
            return qsTr("Mid/side width · Equal-power pan");
        if (kind === 21)
            return qsTr("Captured slices · Repeat · Reverse");
        return qsTr("Limiter · Loudness");
    }

    function nodeIcon(kind: int): string {
        if (kind === 0)
            return "qrc:/EchoDesktop/icons/high-pass.svg";
        if (kind === 1)
            return "qrc:/EchoDesktop/icons/equalizer.svg";
        if (kind === 2)
            return "qrc:/EchoDesktop/icons/dynamics.svg";
        if (kind === 3)
            return "qrc:/EchoDesktop/icons/waveform.svg";
        if (kind === 5)
            return "qrc:/EchoDesktop/icons/high-pass.svg";
        if (kind === 6)
            return "qrc:/EchoDesktop/icons/waveform.svg";
        if (kind === 7)
            return "qrc:/EchoDesktop/icons/tune.svg";
        if (kind >= 8)
            return "qrc:/EchoDesktop/icons/sparkles.svg";
        return "qrc:/EchoDesktop/icons/gain.svg";
    }

    function effectId(kind: int): string {
        return ["restoration", "equalizer", "dynamics", "space", "master", "dehum", "declick", "channelRepair", "sceneVfx", "delayVfx", "modulationVfx", "transformVfx", "digitalDegrade", "driveVfx", "rotaryVfx", "freezeVfx", "granularVfx", "tapeVfx", "pitchVfx", "autoWahVfx", "stereoVfx", "beatRepeatVfx"][kind];
    }

    function effectKind(effectId: string): int {
        return ["restoration", "equalizer", "dynamics", "space", "master", "dehum", "declick", "channelRepair", "sceneVfx", "delayVfx", "modulationVfx", "transformVfx", "digitalDegrade", "driveVfx", "rotaryVfx", "freezeVfx", "granularVfx", "tapeVfx", "pitchVfx", "autoWahVfx", "stereoVfx", "beatRepeatVfx"].indexOf(effectId);
    }

    function buildChainModel(chain: var): var {
        const result = [];
        for (let index = 0; index < chain.length; ++index) {
            const kind = Number(chain[index]);
            if (kind === 4)
                continue;
            result.push({
                effectId: effectId(kind),
                title: nodeTitle(kind),
                summary: nodeSummary(kind),
                iconSource: nodeIcon(kind),
                enabled: draft.effectNodeEnabled(kind)
            });
        }
        return result;
    }

    function buildCatalogModel(chain: var): var {
        return [
            {
                effectId: "restoration",
                title: nodeTitle(0),
                summary: nodeSummary(0),
                categoryId: "restore",
                categoryTitle: qsTr("Restoration"),
                iconSource: nodeIcon(0),
                available: chain.indexOf(0) < 0
            },
            {
                effectId: "equalizer",
                title: nodeTitle(1),
                summary: nodeSummary(1),
                categoryId: "tone",
                categoryTitle: qsTr("Tone"),
                iconSource: nodeIcon(1),
                available: chain.indexOf(1) < 0
            },
            {
                effectId: "dynamics",
                title: nodeTitle(2),
                summary: nodeSummary(2),
                categoryId: "dynamics",
                categoryTitle: qsTr("Dynamics"),
                iconSource: nodeIcon(2),
                available: chain.indexOf(2) < 0
            },
            {
                effectId: "space",
                title: nodeTitle(3),
                summary: nodeSummary(3),
                categoryId: "space",
                categoryTitle: qsTr("Space"),
                iconSource: nodeIcon(3),
                available: chain.indexOf(3) < 0
            },
            {
                effectId: "dehum",
                title: nodeTitle(5),
                summary: nodeSummary(5),
                categoryId: "restore",
                categoryTitle: qsTr("Restoration"),
                iconSource: nodeIcon(5),
                available: chain.indexOf(5) < 0
            },
            {
                effectId: "declick",
                title: nodeTitle(6),
                summary: nodeSummary(6),
                categoryId: "restore",
                categoryTitle: qsTr("Restoration"),
                iconSource: nodeIcon(6),
                available: chain.indexOf(6) < 0
            },
            {
                effectId: "channelRepair",
                title: nodeTitle(7),
                summary: nodeSummary(7),
                categoryId: "restore",
                categoryTitle: qsTr("Restoration"),
                iconSource: nodeIcon(7),
                available: chain.indexOf(7) < 0
            },
            {
                effectId: "sceneVfx",
                title: nodeTitle(8),
                summary: nodeSummary(8),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(8),
                available: chain.indexOf(8) < 0
            },
            {
                effectId: "delayVfx",
                title: nodeTitle(9),
                summary: nodeSummary(9),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(9),
                available: chain.indexOf(9) < 0
            },
            {
                effectId: "modulationVfx",
                title: nodeTitle(10),
                summary: nodeSummary(10),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(10),
                available: chain.indexOf(10) < 0
            },
            {
                effectId: "transformVfx",
                title: nodeTitle(11),
                summary: nodeSummary(11),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(11),
                available: chain.indexOf(11) < 0
            },
            {
                effectId: "digitalDegrade",
                title: nodeTitle(12),
                summary: nodeSummary(12),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(12),
                available: chain.indexOf(12) < 0
            },
            {
                effectId: "driveVfx",
                title: nodeTitle(13),
                summary: nodeSummary(13),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(13),
                available: chain.indexOf(13) < 0
            },
            {
                effectId: "rotaryVfx",
                title: nodeTitle(14),
                summary: nodeSummary(14),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(14),
                available: chain.indexOf(14) < 0
            },
            {
                effectId: "freezeVfx",
                title: nodeTitle(15),
                summary: nodeSummary(15),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(15),
                available: chain.indexOf(15) < 0
            },
            {
                effectId: "granularVfx",
                title: nodeTitle(16),
                summary: nodeSummary(16),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(16),
                available: chain.indexOf(16) < 0
            },
            {
                effectId: "tapeVfx",
                title: nodeTitle(17),
                summary: nodeSummary(17),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(17),
                available: chain.indexOf(17) < 0
            },
            {
                effectId: "pitchVfx",
                title: nodeTitle(18),
                summary: nodeSummary(18),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(18),
                available: chain.indexOf(18) < 0
            },
            {
                effectId: "autoWahVfx",
                title: nodeTitle(19),
                summary: nodeSummary(19),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(19),
                available: chain.indexOf(19) < 0
            },
            {
                effectId: "stereoVfx",
                title: nodeTitle(20),
                summary: nodeSummary(20),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(20),
                available: chain.indexOf(20) < 0
            },
            {
                effectId: "beatRepeatVfx",
                title: nodeTitle(21),
                summary: nodeSummary(21),
                categoryId: "creative",
                categoryTitle: qsTr("Creative"),
                iconSource: nodeIcon(21),
                available: chain.indexOf(21) < 0
            }
        ];
    }

    function ensureCurrentNode(): void {
        if (selectedNodeId === "clip" || selectedNodeId === "master")
            return;
        const kind = effectKind(selectedNodeId);
        if (kind < 0 || draft.effectChain.indexOf(kind) < 0) {
            effectDetails.close();
            selectedNodeId = "clip";
        }
    }

    readonly property var chainModel: buildChainModel(draft.effectChain)
    readonly property var catalogModel: buildCatalogModel(draft.effectChain)

    onDraftChanged: ensureCurrentNode()

    Connections {
        target: rack.draft
        function onEffectChainChanged(): void {
            rack.ensureCurrentNode();
        }
    }

    Popup {
        id: catalogPopup

        parent: Overlay.overlay
        width: Math.min(380, parent.width - 24)
        height: Math.min(470, parent.height - 24)
        padding: 0
        modal: false
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        function presentFrom(item: var): void {
            const point = item.mapToItem(Overlay.overlay, 0, 0);
            const beside = point.x + item.width + 8;
            const target = beside + width <= parent.width - 12 ? beside : point.x - width - 8;
            x = Math.max(12, Math.min(parent.width - width - 12, target));
            y = Math.max(12, Math.min(parent.height - height - 12, point.y));
            open();
        }

        background: null
        contentItem: EffectCatalog {
            effectModel: rack.catalogModel
            onEffectAddRequested: effectId => {
                const kind = rack.effectKind(effectId);
                rack.draft.addEffectNode(kind);
                rack.selectedNodeId = effectId;
                catalogPopup.close();
            }
        }
    }

    component InspectorTab: TabButton {
        id: tab
        implicitHeight: Theme.workbenchBarHeight
        padding: Theme.spaceSm
        background: Item {
            Rectangle {
                anchors.centerIn: parent
                width: Math.min(parent.width - 8, Math.max(64, tab.implicitContentWidth + 28))
                height: Theme.compactControlHeight
                radius: Theme.controlRadius
                color: tab.checked
                    ? (tab.down ? Theme.selectedControlPressed : tab.hovered ? Theme.selectedControlHover : Theme.selectedControlSurface)
                    : tab.down ? Theme.buttonGhostPressed : tab.hovered ? Theme.buttonGhostHover : Theme.transparent
                Behavior on color {
                    enabled: tab.enabled && !tab.down
                    ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
                }
                border.width: tab.visualFocus ? 2 : 0
                border.color: Theme.focusRing
            }
        }
        contentItem: Text {
            text: tab.text
            color: tab.checked ? Theme.accentSelectionText : Theme.textSecondary
            font.pixelSize: Theme.fontBody
            font.weight: tab.checked ? Font.DemiBold : Font.Medium
            renderType: Theme.controlTextRenderType
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        TabBar {
            id: inspectorTabs
            objectName: "waveInspectorTabs"
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.workbenchBarHeight
            padding: 0
            spacing: 0
            background: Rectangle {
                color: Theme.parameterPanel
                Rectangle {
                    width: parent.width
                    height: 1
                    anchors.bottom: parent.bottom
                    color: Theme.border
                }
            }
            InspectorTab { objectName: "waveClipInspectorTab"; text: qsTr("Clip") }
            InspectorTab { objectName: "waveEffectsInspectorTab"; text: qsTr("Effects") }
        }

        StackLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: inspectorTabs.currentIndex

            ScrollView {
                contentWidth: availableWidth
                clip: true
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                BasicAdjustmentPanel {
                    width: parent.width
                    draft: rack.draft
                    hasTimeSelection: rack.hasTimeSelection
                    selectionStartMillis: rack.selectionStartMillis
                    selectionEndMillis: rack.selectionEndMillis
                }
            }

            SoundSignalChain {
                id: signalChain
                effectModel: rack.chainModel
                selectedEffectId: rack.selectedNodeId
                masterEnabled: rack.draft.limiterEnabled
                onEffectSelected: effectId => {
                    rack.selectedNodeId = effectId;
                    if (effectId === "clip")
                        inspectorTabs.currentIndex = 0;
                }
                onEffectEditRequested: effectId => {
                    rack.selectedNodeId = effectId;
                    effectDetails.open();
                }
                onEffectBypassRequested: (effectId, bypassed) => rack.draft.setEffectNodeEnabled(rack.effectKind(effectId), !bypassed)
                onEffectDeleteRequested: effectId => rack.draft.removeEffectNode(rack.effectKind(effectId))
                onEffectMoveRequested: (effectId, direction) => rack.draft.moveEffectNode(rack.effectKind(effectId), direction)
                onAddEffectRequested: catalogPopup.presentFrom(signalChain)
            }
        }
    }

    Popup {
        id: effectDetails
        objectName: "waveEffectParameters"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(parent.width - 40, rack.preferredParameterWidth + 2 * Theme.spaceMd)
        height: Math.min(parent.height - 40, rack.preferredParameterHeight + Theme.controlHeight + 3 * Theme.spaceSm)
        padding: Theme.spaceMd
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape

        background: Rectangle {
            radius: Theme.dialogRadius
            color: Theme.parameterPanel
            border.color: Theme.borderStrong
        }
        Overlay.modal: Rectangle { color: Theme.dialogScrim }

        contentItem: ColumnLayout {
            spacing: 0

            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                ToneEqualizerPanel {
                    anchors.fill: parent
                    visible: rack.currentKind === 1
                    draft: rack.draft
                    responseProvider: rack.meterSource
                }

                DynamicsPanel {
                    anchors.fill: parent
                    visible: rack.currentKind === 2
                    draft: rack.draft
                    meterSource: rack.meterSource
                }

                SpaceReverbPanel {
                    anchors.fill: parent
                    visible: rack.currentKind === 3
                    draft: rack.draft
                }

                MasterOutputPanel {
                    id: masterPanel
                    anchors.fill: parent
                    visible: rack.currentKind === 4
                    draft: rack.draft
                    meterSource: rack.meterSource
                    analyzer: rack.analyzer
                    sourcePath: rack.sourcePath
                    analysisKey: rack.analysisKey
                }

                RestorationPanel {
                    anchors.fill: parent
                    visible: rack.currentKind === 0
                    draft: rack.draft
                }

                DeHumPanel {
                    anchors.fill: parent
                    visible: rack.currentKind === 5
                    draft: rack.draft
                }

                DeClickPanel {
                    anchors.fill: parent
                    visible: rack.currentKind === 6
                    draft: rack.draft
                }

                ChannelRepairPanel {
                    anchors.fill: parent
                    visible: rack.currentKind === 7
                    draft: rack.draft
                }

                CreativeVfxPanel {
                    anchors.fill: parent
                    visible: rack.currentKind >= 8 && rack.currentKind <= 21
                    draft: rack.draft
                    familyKind: rack.currentKind
                    hasTimeSelection: rack.hasTimeSelection
                    selectionStartMillis: rack.selectionStartMillis
                    selectionEndMillis: rack.selectionEndMillis
                    onFamilySelected: kind => rack.selectedNodeId = rack.effectId(kind)
                }

            }
            EchoButton {
                Layout.alignment: Qt.AlignRight
                text: qsTr("Done")
                ghost: true
                onClicked: effectDetails.close()
            }
        }
    }
}
