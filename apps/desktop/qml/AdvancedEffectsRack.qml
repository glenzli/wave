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
    property bool editingClip: false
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

    readonly property var effectIds: [
        "restoration", "equalizer", "dynamics", "space", "master", "dehum", "declick",
        "channelRepair", "sceneVfx", "delayVfx", "modulationVfx", "transformVfx",
        "digitalDegrade", "driveVfx", "rotaryVfx", "freezeVfx", "granularVfx", "tapeVfx",
        "pitchVfx", "autoWahVfx", "stereoVfx", "beatRepeatVfx"
    ]

    function effectKind(id: string): int {
        return effectIds.indexOf(id);
    }

    function buildChainModel(chain: var): var {
        const result = [];
        for (let index = 0; index < chain.length; ++index) {
            const kind = Number(chain[index]);
            if (kind === 4)
                continue;
            result.push({
                effectId: effectIds[kind],
                title: nodeTitle(kind),
                summary: nodeSummary(kind),
                iconSource: nodeIcon(kind),
                enabled: draft.effectNodeEnabled(kind)
            });
        }
        return result;
    }

    function buildCatalogModel(chain: var): var {
        const titles = {
            restore: qsTr("Restoration"), tone: qsTr("Tone"), dynamics: qsTr("Dynamics"),
            space: qsTr("Space"), creative: qsTr("Creative")
        };
        const categories = ["restore", "tone", "dynamics", "space", "", "restore", "restore", "restore"];
        const keywords = {
            restoration: "denoise de-noise de-esser de-plosive deess noise sibilance",
            equalizer: "eq filter shelves",
            dynamics: "compressor compression",
            space: "reverb room convolution reverberation",
            dehum: "hum mains",
            declick: "de-click click crackle",
            delayVfx: "delay echo slapback"
        };
        return effectIds.map((id, kind) => {
            const category = categories[kind] || "creative";
            return {
                effectId: id,
                title: nodeTitle(kind),
                summary: nodeSummary(kind),
                categoryId: category,
                categoryTitle: titles[category],
                iconSource: nodeIcon(kind),
                keywords: keywords[id] || "",
                available: chain.indexOf(kind) < 0
            };
        }).filter(entry => entry.effectId !== "master");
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

    function openEffectCatalog(anchor: Item): void {
        inspectorTabs.currentIndex = 1;
        catalogPopup.presentFrom(anchor);
    }

    EffectCatalogPopup {
        id: catalogPopup
        targetTitle: rack.editingClip ? qsTr("Clip effects") : qsTr("Source effects")
        unavailableLabel: qsTr("In chain")
        effectModel: rack.catalogModel
        onEffectAddRequested: effectId => {
            const kind = rack.effectKind(effectId);
            if (kind < 0 || rack.draft.effectChain.indexOf(kind) >= 0)
                return;
            rack.draft.addEffectNode(kind);
            rack.selectedNodeId = effectId;
            Qt.callLater(() => {
                if (rack.visible && rack.selectedNodeId === effectId)
                    effectDetails.open();
            });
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
                onAddEffectRequested: anchor => rack.openEffectCatalog(anchor)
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
