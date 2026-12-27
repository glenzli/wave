//! Review exact model-processed audio and commit it through the existing
//! project revision and source provenance contracts.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop
import "Timecode.js" as Timecode

Popup {
    id: dialog
    required property var shell
    required property var workspace
    required property var editor
    property var source: null
    property var target: null
    property int minimumMillis: 0
    property int maximumMillis: 0
    property string mode: "denoise"
    property string sourceLabel: ""
    property bool timelineMode: false
    property string activePath: ""
    property real auditionStartMillis: 0
    property var heard: ({})
    property string notice: ""
    readonly property var modes: [
        {
            key: "denoise",
            title: qsTr("Neural noise reduction"),
            description: qsTr("Reduce background noise in speech recordings."),
            model: "DeepFilterNet3"
        },
        {
            key: "restore",
            title: qsTr("Speech restoration"),
            description: qsTr("Repair noisy, reverberant or distorted speech."),
            model: "NemotronLabs RE-USE"
        },
        {
            key: "separate_vocals",
            title: qsTr("Separate vocals and accompaniment"),
            description: qsTr("Extract vocals from a musical mixture. Review both aligned stems."),
            model: "Mel-Band RoFormer"
        }
    ]
    readonly property var modeSpec: modes.find(row => row.key === mode) || modes[0]
    readonly property var start: Timecode.parse(startField.text)
    readonly property var end: Timecode.parse(endField.text)
    readonly property bool validRange: start !== null && end !== null && start >= minimumMillis && end <= maximumMillis && end > start && end - start <= 60000
    readonly property bool running: waveAudioEdit.running
    readonly property bool accepting: waveAudioEdit.accepting
    readonly property var details: waveAudioEdit.details || ({})
    readonly property var artifacts: details.artifacts || []
    readonly property bool reviewed: artifacts.length > 0 && artifacts.every(a => heard[a.role] === true)
    readonly property bool hasResult: artifacts.length > 0
    readonly property bool busy: running || accepting
    parent: Overlay.overlay
    x: Math.round((parent.width - width) / 2)
    y: Math.round((parent.height - height) / 2)
    width: Math.min(580, parent.width - 32)
    padding: 18
    modal: true
    dim: true
    focus: true
    closePolicy: Popup.NoAutoClose
    background: Rectangle {
        radius: 10
        color: Theme.panelRaised
        border.color: Theme.border
    }

    function present(kind, requestedStart, requestedEnd): bool {
        if (shell.processing || !shell.flushDrafts())
            return false;
        let sourceValue = null;
        let selected = null;
        timelineMode = shell.multitrack;
        if (timelineMode) {
            const range = workspace.timelineEditSelection;
            if (!range)
                return false;
            const clip = workspace.clipById(range.clip_id);
            const location = workspace.clipLocation(clip.id);
            const track = workspace.tracks[location.trackIndex];
            const pinned = (workspace.document.clipSources || []).find(s => s.clipId === clip.id);
            const asset = workspace.sourceAsset(clip);
            if (!pinned || !asset || asset.pathStatus === "missing")
                return false;
            sourceValue = Object.assign({}, asset, pinned, {
                id: clip.assetId,
                adjustmentRevision: clip.adjustmentRevisionId
            });
            minimumMillis = clip.timelineStartMillis;
            maximumMillis = clip.timelineStartMillis + clip.sourceEndMillis - clip.sourceStartMillis;
            selected = {
                project_id: workspace.document.id,
                revision_id: Number(workspace.document.revisionId),
                track_id: track.id,
                clip_id: clip.id,
                clipStart: clip.timelineStartMillis,
                sourceStart: clip.sourceStartMillis
            };
            sourceLabel = track.name + " / " + SoundSemantics.sourceTitle(asset);
            const start = requestedStart === undefined ? range.start_ms : requestedStart;
            const end = requestedEnd === undefined
                ? (workspace.selectedTimeRange ? range.end_ms : Math.min(range.end_ms, start + 60000))
                : requestedEnd;
            if (start < minimumMillis || end > maximumMillis || !(end > start))
                return false;
            startField.text = Timecode.format(start);
            endField.text = Timecode.format(end);
        } else {
            if (!editor.hasAsset || shell.clipId || editor.asset.pathStatus === "missing")
                return false;
            sourceValue = editor.asset;
            minimumMillis = 0;
            maximumMillis = Number(sourceValue.durationMillis);
            sourceLabel = SoundSemantics.sourceTitle(sourceValue);
            const a = requestedStart === undefined ? (editor.timeline.hasTimeSelection ? editor.timeline.selectionStartMillis : editor.adjustment.trimStartMillis) : requestedStart;
            const b = requestedEnd === undefined ? (editor.timeline.hasTimeSelection ? editor.timeline.selectionEndMillis : editor.adjustment.trimEndMillis) : requestedEnd;
            startField.text = Timecode.format(a);
            endField.text = Timecode.format(requestedEnd === undefined && !editor.timeline.hasTimeSelection ? Math.min(b, a + 60000) : b);
        }
        player.stop();
        workspace.stopPlayback();
        materialPlayer.stop();
        source = sourceValue;
        target = selected;
        mode = modes.some(row => row.key === kind) ? kind : "denoise";
        waveAudioEdit.discard();
        heard = ({});
        notice = "";
        activePath = "";
        replaceCheck.checked = timelineMode;
        open();
        return true;
    }
    function generate(): void {
        if (busy || !source || !validRange)
            return;
        materialPlayer.stop();
        heard = ({});
        notice = "";
        activePath = "";
        const a = Math.round(start), b = Math.round(end);
        const placement = target ? {
            project_id: target.project_id,
            revision_id: target.revision_id,
            track_id: target.track_id,
            clip_id: target.clip_id,
            start_ms: a,
            end_ms: b
        } : null;
        const offset = target ? target.sourceStart - target.clipStart : 0;
        waveAudioEdit.request({
            kind: mode,
            asset_id: source.id,
            adjustment_revision: Number(source.adjustmentRevision || 0),
            start_ms: a + offset,
            end_ms: b + offset,
            target: placement
        }, source, inferencePrefs.runtimeEndpoint);
    }
    function audition(path): void {
        if (busy || !path)
            return;
        if (materialPlayer.active && activePath === path) {
            materialPlayer.stop();
            return;
        }
        const position = materialPlayer.active && activePath.length ? materialPlayer.position : 0;
        auditionStartMillis = position < details.duration_ms ? position : 0;
        player.stop();
        materialPlayer.stop();
        activePath = path;
        materialPlayer.play(path, auditionStartMillis);
    }
    function commit(): void {
        if (busy || !reviewed || !shell.flushDrafts())
            return;
        materialPlayer.stop();
        activePath = "";
        waveAudioEdit.accept(timelineMode && replaceCheck.checked ? "replace" : "material", qsTr("Accompaniment"));
    }
    function discardAndClose(): void {
        if (accepting)
            return;
        materialPlayer.stop();
        activePath = "";
        waveAudioEdit.discard();
        close();
    }
    function timeLabel(ms): string {
        return Timecode.format(Math.max(0, Math.round(ms)));
    }
    Connections {
        target: materialPlayer
        function onPositionChanged(): void {
            if (!dialog.visible || !dialog.hasResult || !dialog.activePath
                || materialPlayer.position <= dialog.auditionStartMillis || materialPlayer.errorText)
                return;
            const selected = dialog.artifacts.find(a => a.path === dialog.activePath);
            const role = selected ? selected.role : dialog.activePath === dialog.details.input_path ? "original" : "";
            if (!role || dialog.heard[role])
                return;
            const next = Object.assign({}, dialog.heard);
            next[role] = true;
            dialog.heard = next;
        }
    }
    Connections {
        target: waveAudioEdit
        function onAccepted(result) {
            backend.refresh();
            shell.refreshSources();
            shell.projectDirty = true;
            if (result.project_id) {
                const revision = backend.soundAssembly(result.project_id);
                if (!revision || revision.error) {
                    notice = qsTr("The audio was saved. Reopen the project to see the updated timeline.");
                    return;
                }
                workspace.acceptClipRevision(revision);
                shell.multitrack = true;
                const id = result.clip_ids[0];
                const location = workspace.clipLocation(id);
                if (location)
                    workspace.selectClip(location.trackIndex, id);
                if (workspace.selectedClip)
                    workspace.seekTo(workspace.selectedClip.timelineStartMillis);
            } else if (shell.multitrack && result.asset_ids.length) {
                workspace.revealMaterial(result.asset_ids[0]);
            } else if (result.asset_ids.length) {
                shell.selectedAsset = shell.assets.find(asset => asset.id === result.asset_ids[0]) || shell.selectedAsset;
            }
            dialog.close();
        }
    }
    onClosed: {
        materialPlayer.stop();
        activePath = "";
    }
    contentItem: ColumnLayout {
        spacing: 12
        RowLayout {
            Layout.fillWidth: true
            EchoIcon {
                source: "qrc:/EchoDesktop/icons/sparkles.svg"
                size: 18
                color: Theme.textPrimary
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("AI audio repair")
                font.pixelSize: 16
                font.weight: Font.DemiBold
                color: Theme.textPrimary
            }
            Text {
                text: qsTr("Local model")
                font.pixelSize: Theme.fontMeta
                color: Theme.textMuted
            }
        }
        Text {
            Layout.fillWidth: true
            text: dialog.sourceLabel
            textFormat: Text.PlainText
            elide: Text.ElideMiddle
            color: Theme.textSecondary
            font.pixelSize: Theme.fontBody
        }
        EchoComboBox {
            Layout.fillWidth: true
            model: dialog.modes
            textRole: "title"
            selectionIndex: dialog.modes.findIndex(row => row.key === dialog.mode)
            enabled: !dialog.busy
            onActivated: {
                dialog.mode = dialog.modes[currentIndex].key;
                waveAudioEdit.discard();
                dialog.heard = ({});
                materialPlayer.stop();
                dialog.activePath = "";
            }
        }
        Text {
            Layout.fillWidth: true
            text: dialog.modeSpec.model + " · " + dialog.modeSpec.description
            wrapMode: Text.Wrap
            color: Theme.textMuted
            font.pixelSize: Theme.fontBody
        }
        RowLayout {
            Layout.fillWidth: true
            Text {
                text: qsTr("Start")
                color: Theme.textSecondary
                font.pixelSize: Theme.fontMeta
            }
            EchoTextField {
                id: startField
                Layout.fillWidth: true
                font.family: "Menlo"
                enabled: !dialog.busy && !dialog.hasResult
                Accessible.name: qsTr("Start")
            }
            Text {
                text: qsTr("End")
                color: Theme.textSecondary
                font.pixelSize: Theme.fontMeta
            }
            EchoTextField {
                id: endField
                Layout.fillWidth: true
                font.family: "Menlo"
                enabled: !dialog.busy && !dialog.hasResult
                Accessible.name: qsTr("End")
            }
        }
        Text {
            Layout.fillWidth: true
            visible: !dialog.validRange
            text: qsTr("Choose at most 60 seconds within the selected source or clip.")
            wrapMode: Text.Wrap
            color: Theme.warningText
            font.pixelSize: Theme.fontMeta
        }
        Text {
            Layout.fillWidth: true
            text: dialog.timelineMode ? qsTr("The model reads the pinned clip's processed source. Clip and track mixing are retained.") : qsTr("The model reads the original selection. The result becomes a separate source.")
            wrapMode: Text.Wrap
            color: Theme.textMuted
            font.pixelSize: Theme.fontMeta
        }
        Rectangle {
            Layout.fillWidth: true
            visible: dialog.hasResult
            implicitHeight: candidateRows.implicitHeight + 20
            radius: 7
            color: Theme.panelInset
            border.color: Theme.border
            ColumnLayout {
                id: candidateRows
                anchors.fill: parent
                anchors.margins: 10
                spacing: 6
                Repeater {
                    model: [
                        {
                            role: "original",
                            path: dialog.details.input_path || ""
                        }
                    ].concat(dialog.artifacts)
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        EchoIconButton {
                            source: dialog.activePath === modelData.path && materialPlayer.active ? "qrc:/EchoDesktop/icons/stop.svg" : "qrc:/EchoDesktop/icons/play.svg"
                            toolTipText: qsTr("Audition")
                            enabled: modelData.path.length > 0 && !dialog.busy
                            onClicked: dialog.audition(modelData.path)
                        }
                        Text {
                            Layout.fillWidth: true
                            text: modelData.role === "original" ? qsTr("Original selection") : modelData.role === "vocals" ? qsTr("Vocals") : modelData.role === "accompaniment" ? qsTr("Accompaniment") : qsTr("Processed candidate")
                            color: Theme.textPrimary
                            font.pixelSize: Theme.fontBody
                        }
                        Text {
                            text: dialog.heard[modelData.role] ? qsTr("Heard") : ""
                            font.pixelSize: Theme.fontMeta
                            color: Theme.textMuted
                        }
                    }
                }
                Text {
                    Layout.fillWidth: true
                    visible: materialPlayer.active && dialog.activePath.length > 0
                    text: dialog.timeLabel(materialPlayer.position) + " / " + dialog.timeLabel(materialPlayer.duration)
                    font.pixelSize: Theme.fontMeta
                    color: Theme.textSecondary
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("48 kHz · stereo · %1").arg(dialog.timeLabel(dialog.details.duration_ms || 0))
                    font.pixelSize: Theme.fontMeta
                    color: Theme.textMuted
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Switch takes during playback to compare at the same time.")
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.fontMeta
                    color: Theme.textMuted
                }
            }
        }
        EchoCheckBox {
            id: replaceCheck
            visible: dialog.timelineMode
            text: qsTr("Replace the exact interval in the timeline")
            enabled: !dialog.busy
        }
        Text {
            Layout.fillWidth: true
            visible: dialog.timelineMode && replaceCheck.checked && dialog.mode === "separate_vocals"
            text: qsTr("Vocals replace the selected interval. Accompaniment is added on a new aligned track.")
            wrapMode: Text.Wrap
            color: Theme.textSecondary
            font.pixelSize: Theme.fontMeta
        }
        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: dialog.notice || waveAudioEdit.error || (dialog.activePath ? materialPlayer.errorText : "")
            wrapMode: Text.Wrap
            color: Theme.warningText
            font.pixelSize: Theme.fontBody
        }
        RowLayout {
            Layout.fillWidth: true
            BusyIndicator {
                visible: dialog.busy
                running: visible
                implicitHeight: 22
                implicitWidth: 22
            }
            Text {
                Layout.fillWidth: true
                visible: dialog.busy
                text: waveAudioEdit.stopping ? qsTr("Discarding result when the local job finishes…") : dialog.accepting ? qsTr("Keeping audio…") : qsTr("Processing locally…")
                wrapMode: Text.Wrap
                color: Theme.textMuted
                font.pixelSize: Theme.fontMeta
            }
            EchoButton {
                text: dialog.running ? qsTr("Cancel") : qsTr("Close")
                ghost: true
                enabled: !dialog.accepting
                onClicked: dialog.discardAndClose()
            }
            EchoButton {
                text: qsTr("Generate preview")
                enabled: !dialog.busy && dialog.validRange
                ghost: dialog.hasResult
                onClicked: dialog.generate()
            }
            EchoButton {
                visible: dialog.hasResult
                text: dialog.timelineMode && replaceCheck.checked ? qsTr("Apply to timeline") : qsTr("Keep in project")
                enabled: !dialog.busy && dialog.reviewed
                onClicked: dialog.commit()
            }
        }
    }
}
