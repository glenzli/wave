//! Project conversation and review cards for Wave's editing sidebar.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop
import "Timecode.js" as Timecode
import "SoundAssemblyEditing.js" as AssemblyEditing

Rectangle {
    id: dock
    objectName: "waveAssistantSidebar"
    required property var shell
    required property var editor
    required property var assembly
    property bool wholeProject: shell.multitrack ? !assembly.editingRange : !editor.timeline.hasTimeSelection
    property bool musicOnly: false
    readonly property bool musicScope: shell.multitrack && musicOnly
    property bool includeTranscript: false
    property bool measureDialogue: false
    property string notice: ""
    property string sendingText: ""
    readonly property Item reviewAnchor: reviewSurface
    readonly property var editSurface: shell.multitrack ? assembly : editor
    readonly property var contextRange: musicScope || wholeProject ? null
        : shell.multitrack ? assembly.selectedTimeRange
        : editor.timeline.hasTimeSelection ? {start: editor.timeline.selectionStartMillis, end: editor.timeline.selectionEndMillis} : null
    readonly property bool choosingRangeTarget: shell.multitrack && !musicScope && !wholeProject && !!assembly.selectedTimeRange
    readonly property var rangeTargets: {
        if (!choosingRangeTarget)
            return [];
        const range = assembly.selectedTimeRange;
        const targets = [];
        for (let trackIndex = 0; trackIndex < assembly.tracks.length; ++trackIndex) {
            const track = assembly.tracks[trackIndex];
            for (const clip of track.clips) {
                if (clip.timelineStartMillis > range.start || AssemblyEditing.end(clip) < range.end)
                    continue;
                const asset = assembly.sourceAsset(clip);
                targets.push({trackIndex: trackIndex, clipId: clip.id,
                    label: asset ? track.name + " / " + SoundSemantics.sourceTitle(asset) : track.name});
            }
        }
        return targets;
    }
    signal closeRequested
    color: Theme.panelRaised
    implicitWidth: Math.max(Theme.editorInspectorWidth, Math.min(376, Math.round(shell.width * 0.27)))
    Accessible.role: Accessible.Pane
    Accessible.name: qsTr("AI conversation")
    onVisibleChanged: if (visible && !waveAssistantValidation)
        Qt.callLater(() => {
            if (visible)
                picker.ensureCatalog();
        })
    function editContext(scope: string, include: bool): var {
        return shell.assistantContext(scope, include);
    }
    function send(): void {
        const text = composer.text.trim();
        if (!text || shell.processing || waveAssistant.busy || !picker.usable)
            return;
        if (!shell.flushDrafts())
            return;
        const context = editContext(musicScope ? "music" : wholeProject ? "project" : "selection",
            !musicScope && includeTranscript);
        if (!context) {
            notice = musicScope ? qsTr("Import an aligned Rhythm score first.") : qsTr("Select audio or open a project first.");
            return;
        }
        notice = "";
        sendingText = text;
        if (shell.multitrack && !musicScope && !wholeProject && measureDialogue) {
            if (shell.sendDialogueMessage(text))
                composer.clear();
            return;
        }
        composer.clear();
        waveAssistant.send(text, context);
    }
    function targetLabel(op: var): string {
        if (op.track_id) {
            const track = assembly.tracks.find(t => t.id === op.track_id);
            return (track ? track.name : op.track_id.slice(0, 8)) + " · ";
        }
        if (op.clip_id) {
            for (const track of assembly.tracks) {
                const clip = track.clips.find(c => c.id === op.clip_id);
                if (!clip)
                    continue;
                const asset = assembly.sourceAsset(clip);
                return track.name + " / " + (asset ? SoundSemantics.sourceTitle(asset) : op.clip_id.slice(0, 8)) + " · ";
            }
            return op.clip_id.slice(0, 8) + " · ";
        }
        return "";
    }
    function operationLabel(op: var): string {
        const db = v => (v / 100).toFixed(1) + " dB";
        const span = (a, b) => (a / 1000).toFixed(2) + "–" + (b / 1000).toFixed(2) + " s";
        switch (op.operation) {
        case "rough_cut":
            return qsTr("Remove %1 across all tracks").arg(span(op.start_ms, op.end_ms)) + " · " + op.reason;
        case "music_cut":
            return qsTr("Re-cut the score to %1").arg(Timecode.format(op.target_ms)) + "\n"
                + op.cuts.map(cut => qsTr("Bars %1–%2").arg(cut.bars.first_bar).arg(cut.bars.last_bar)).join(" · ");
        case "scene_transition":
            return qsTr("Wall-to-room transition · %1").arg(span(op.plan.start_ms, op.plan.end_ms)) + " · " + op.plan.reason;
        case "dialogue_repair":
            return op.plan.operations.map(operation => operationLabel(operation)).join(" + ")
                + " · " + span(op.plan.start_ms, op.plan.end_ms);
        case "gain":
            return op.delta_centibels === undefined ? qsTr("Gain %1").arg(db(op.value))
                : qsTr("Gain change %1").arg(db(op.delta_centibels));
        case "denoise":
            return qsTr("Neural noise reduction");
        case "generate_sound":
            return (op.ambience ? qsTr("Generate ambience") : qsTr("Generate sound effect")) + " · " + qsTr("%1 s").arg(op.duration_seconds);
        case "place_sound":
            return qsTr("Place sound at %1 s").arg((op.start_ms / 1000).toFixed(3));
        case "replace_sound":
            return op.material_id ? qsTr("Replace the selected range with project material")
                : qsTr("Replace the selected range with generated sound");
        case "low_cut":
            return qsTr("Low cut %1 Hz").arg(op.value);
        case "fades":
            return qsTr("Fades %1 / %2 ms").arg(op.fade_in_ms).arg(op.fade_out_ms);
        case "trim":
            return qsTr("Trim %1").arg(span(op.start_ms, op.end_ms));
        case "hide":
            return qsTr("Remove %1").arg(span(op.start_ms, op.end_ms));
        case "mute":
            return qsTr("Silence %1").arg(span(op.start_ms, op.end_ms));
        case "restore":
            return qsTr("Restore %1").arg(span(op.start_ms, op.end_ms));
        case "segment_gain":
            return qsTr("Range %1 · gain %2").arg(span(op.start_ms, op.end_ms)).arg(db(op.value));
        case "equalizer_band":
            return qsTr("EQ band %1 · %2 Hz · %3 · Q %4 · %5").arg(op.index + 1).arg(op.frequency_hz).arg(db(op.value)).arg((op.q_hundredths / 100).toFixed(2)).arg(op.enabled ? qsTr("On") : qsTr("Off"));
        case "compressor":
            return qsTr("Compressor %1 · %2:1 · %3/%4 ms · makeup %5").arg(db(op.threshold)).arg((op.ratio_tenths / 10).toFixed(1)).arg(op.attack_ms).arg(op.release_ms).arg(db(op.makeup));
        case "declick":
            return qsTr("De-click %1%").arg(op.repair_percent);
        case "deesser":
            return qsTr("De-ess %1 Hz · threshold %2 · reduction %3").arg(op.frequency_hz).arg(db(op.threshold)).arg(db(op.value));
        case "noise_reduction":
            return qsTr("Noise reduction %1").arg(db(op.value));
        case "dehum":
            return qsTr("De-hum %1 Hz").arg(op.hz);
        case "limiter":
            return qsTr("Limiter %1").arg(db(op.value));
        case "track_gain":
            return qsTr("Track gain %1").arg(db(op.value));
        case "track_volume_point":
            return qsTr("Volume point · %1 · %2").arg(Timecode.format(op.start_ms)).arg(db(op.value));
        case "track_pan":
            return qsTr("Track pan %1%").arg(op.value);
        case "track_mute":
            return op.enabled ? qsTr("Mute track") : qsTr("Unmute track");
        case "clip_gain":
            return qsTr("Clip gain %1").arg(db(op.value));
        case "clip_pan":
            return qsTr("Clip pan %1%").arg(op.value);
        case "clip_mute":
            return op.enabled ? qsTr("Mute clip") : qsTr("Unmute clip");
        case "clip_fades":
            return qsTr("Clip fades %1 / %2 ms").arg(op.fade_in_ms).arg(op.fade_out_ms);
        case "move_clip":
            return qsTr("Move clip to %1 s").arg((op.start_ms / 1000).toFixed(2));
        default:
            return op.operation;
        }
    }
    function actionLabel(action: string): string {
        switch (action) {
        case "transcribe":
            return qsTr("Transcribe selected audio");
        case "noise_profile":
            return qsTr("Capture noise profile");
        case "vox_dubbing":
            return qsTr("Open Vox dubbing");
        case "rhythm_cue":
            return qsTr("Arrange music in Rhythm");
        case "analyze_output":
            return qsTr("Analyze output loudness");
        case "neural_denoise":
            return qsTr("Neural noise reduction");
        case "speech_restore":
            return qsTr("Speech restoration");
        case "separate_vocals":
            return qsTr("Separate vocals and accompaniment");
        case "generate_narration":
            return qsTr("Generate narration");
        case "generate_sound":
            return qsTr("Generate sound effect");
        case "generate_music":
            return qsTr("Generate short background music");
        case "export":
            return qsTr("Export audio");
        default:
            return "";
        }
    }
    function errorLabel(code: string): string {
        if (!code)
            return "";
        if (code === "conversation_cancelled")
            return qsTr("Conversation cancelled");
        if (code === "conversation_interrupted")
            return qsTr("Conversation interrupted");
        if (code.includes("unavailable") || code.includes("login"))
            return qsTr("Provider unavailable. Check the installed CLI and its account.");
        if (code.includes("timeout"))
            return qsTr("The provider timed out.");
        if (code.includes("tool_blocked") || code.includes("isolation"))
            return qsTr("The provider could not run inside the editing scope.");
        return qsTr("AI request failed (%1)").arg(code);
    }
    Connections {
        target: waveAssistant
        function onHistoryChanged() {
            if (!waveAssistant.busy)
                sendingText = "";
            Qt.callLater(() => messages.positionViewAtEnd());
        }
        function onStateChanged() {
            if (!waveAssistant.busy) {
                sendingText = "";
                Qt.callLater(() => messages.positionViewAtEnd());
            }
        }
    }
    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.spaceMd
            Layout.rightMargin: Theme.spaceSm
            Layout.preferredHeight: Theme.workbenchBarHeight - 1
            spacing: 6
            Rectangle {
                Layout.preferredWidth: dockHeading.implicitWidth + 16
                Layout.preferredHeight: Theme.compactControlHeight
                color: Theme.surfaceSubtle
                radius: Theme.controlRadius
                Row {
                    id: dockHeading
                    anchors.centerIn: parent
                    spacing: 6
                    EchoIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        source: "qrc:/EchoDesktop/icons/conversation.svg"
                        size: Theme.controlIconSize
                        color: Theme.textPrimary
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: qsTr("Conversation")
                        color: Theme.textPrimary
                        font.pixelSize: Theme.fontTitle
                        font.weight: Theme.documentTitleWeight
                        renderType: Theme.controlTextRenderType
                    }
                }
            }
            Item { Layout.fillWidth: true }
            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/plus.svg"
                toolTipText: qsTr("New conversation")
                focusPolicy: Qt.TabFocus
                enabled: !waveAssistant.busy
                onClicked: waveAssistant.newConversation()
            }
            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                rotation: -90
                toolTipText: qsTr("Hide AI editor")
                focusPolicy: Qt.TabFocus
                onClicked: dock.closeRequested()
            }
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: Theme.border
        }
        ListView {
            id: messages
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: Theme.spaceLg
            topMargin: Theme.spaceMd
            bottomMargin: Theme.spaceMd
            model: waveAssistant.exchanges
            leftMargin: Theme.spaceLg
            rightMargin: Theme.spaceLg
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}
            delegate: ColumnLayout {
                id: entry
                required property var modelData
                width: messages.width - messages.leftMargin - messages.rightMargin - Theme.spaceXs
                spacing: Theme.spaceSm
                Rectangle {
                    Layout.fillWidth: true
                    Layout.leftMargin: Theme.spaceLg
                    implicitHeight: userText.implicitHeight + 2 * Theme.spaceSm
                    radius: Theme.dialogRadius
                    color: Theme.surfaceSubtle
                    Text {
                        id: userText
                        anchors.fill: parent
                        anchors.margins: Theme.spaceSm
                        text: entry.modelData.user || ""
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        color: Theme.textPrimary
                        font.pixelSize: Theme.fontReading
                        lineHeight: 1.3
                        renderType: Theme.controlTextRenderType
                    }
                }
                Text {
                    Layout.fillWidth: true
                    visible: !!entry.modelData.reply
                    text: entry.modelData.reply || ""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.textPrimary
                    font.pixelSize: Theme.fontReading
                    lineHeight: 1.35
                    renderType: Theme.controlTextRenderType
                }
                Text {
                    Layout.fillWidth: true
                    visible: !!entry.modelData.error
                    text: dock.errorLabel(entry.modelData.error)
                    wrapMode: Text.Wrap
                    color: Theme.warningText
                    font.pixelSize: Theme.fontMeta
                }
                Rectangle {
                    visible: !!entry.modelData.proposal
                    Layout.fillWidth: true
                    radius: Theme.dialogRadius
                    color: Theme.accentSurfaceQuiet
                    border.color: Theme.border
                    implicitHeight: reviewColumn.implicitHeight + 16
                    ColumnLayout {
                        id: reviewColumn
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 8
                        spacing: 5
                        Text {
                            text: qsTr("Proposed edits")
                            font.pixelSize: Theme.fontSection
                            font.weight: Font.DemiBold
                            color: Theme.textPrimary
                        }
                        Text {
                            readonly property var plan: entry.modelData.proposal ? entry.modelData.proposal.timeline_plan : null
                            Layout.fillWidth: true
                            visible: !!plan
                            text: plan ? qsTr("Edit range %1").arg(Timecode.format(plan.start_ms) + " – " + Timecode.format(plan.end_ms)) : ""
                            font.pixelSize: Theme.fontMeta
                            color: Theme.textMuted
                            wrapMode: Text.Wrap
                        }
                        Repeater {
                            model: entry.modelData.proposal ? (entry.modelData.proposal.timeline_plan ? entry.modelData.proposal.timeline_plan.operations : entry.modelData.proposal.edits) : []
                            delegate: Text {
                                required property var modelData
                                Layout.fillWidth: true
                                text: dock.targetLabel(modelData) + dock.operationLabel(modelData)
                                textFormat: Text.PlainText
                                font.pixelSize: Theme.fontBody
                                color: Theme.textPrimary
                                wrapMode: Text.Wrap
                            }
                        }
                        Text {
                            Layout.fillWidth: true
                            visible: !!(entry.modelData.proposal && entry.modelData.proposal.action)
                            text: dock.actionLabel(entry.modelData.proposal ? entry.modelData.proposal.action || "" : "") + (entry.modelData.proposal && entry.modelData.proposal.duration_seconds ? " · " + qsTr("%1 s").arg(entry.modelData.proposal.duration_seconds) : "")
                            font.pixelSize: Theme.fontBody
                            color: Theme.textPrimary
                            wrapMode: Text.Wrap
                        }
                        Text {
                            Layout.fillWidth: true
                            visible: !!(entry.modelData.proposal && entry.modelData.proposal.action_text)
                            text: entry.modelData.proposal ? entry.modelData.proposal.action_text || "" : ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                        }
                        RowLayout {
                            visible: !entry.modelData.resolution
                            Layout.fillWidth: true
                            spacing: Theme.spaceSm
                            Item { Layout.fillWidth: true }
                            EchoButton {
                                objectName: "dismissAssistantTurn"
                                text: qsTr("Dismiss")
                                compact: true
                                ghost: true
                                enabled: !shell.processing && !waveAssistant.busy
                                onClicked: shell.resolveAssistantReview(entry.modelData.id, entry.modelData.proposal, "dismissed", null)
                            }
                            EchoButton {
                                objectName: "applyAssistantTurn"
                                text: entry.modelData.proposal?.scope === "music" ? qsTr("Review re-cut")
                                    : shell.assistantUsesTimelineReview(entry.modelData.proposal)
                                    || shell.assistantUsesVolumeReview(entry.modelData.proposal)
                                    || shell.assistantUsesSceneReview(entry.modelData.proposal)
                                    || shell.assistantUsesClipReview(entry.modelData.proposal)
                                    || shell.assistantUsesRoughCut(entry.modelData.proposal) ? qsTr("Prepare audition")
                                    : entry.modelData.proposal && entry.modelData.proposal.action ? qsTr("Start workflow") : qsTr("Apply")
                                compact: true
                                enabled: !shell.processing && !waveAssistant.busy
                                onClicked: {
                                    dock.notice = shell.applyAssistantProposal(entry.modelData.id, entry.modelData.proposal) ? "" : qsTr("The selection or edit changed. Ask again using the current project.");
                                }
                            }
                        }
                        Text {
                            readonly property var appliedRanges: entry.modelData.applied_dialogue_ranges || []
                            readonly property var appliedClips: entry.modelData.applied_clip_ids || []
                            readonly property var appliedRoughCuts: entry.modelData.applied_rough_cut_ranges || []
                            visible: !!entry.modelData.resolution
                            text: appliedRanges.length ? qsTr("Applied %1 dialogue repairs").arg(appliedRanges.length)
                                : appliedRoughCuts.length ? qsTr("Applied rough cuts: %1").arg(appliedRoughCuts.length)
                                : appliedClips.length ? qsTr("Applied clip edits: %1").arg(appliedClips.length)
                                : entry.modelData.resolution === "applied" ? qsTr("Applied")
                                : entry.modelData.resolution === "started" ? qsTr("Workflow started") : qsTr("Dismissed")
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontMeta
                        }
                    }
                }
                Text {
                    text: (entry.modelData.provider === "agy" ? "Gemini" : "Codex") + " · " + entry.modelData.model
                    color: Theme.textMuted
                    font.pixelSize: 10
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
            }
            footer: ColumnLayout {
                width: messages.width - messages.leftMargin - messages.rightMargin - Theme.spaceXs
                spacing: 5
                visible: waveAssistant.busy && dock.sendingText.length > 0
                Text {
                    Layout.fillWidth: true
                    text: dock.sendingText
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.textSecondary
                }
                Text {
                    text: qsTr("Working…")
                    font.pixelSize: Theme.fontMeta
                    color: Theme.textMuted
                }
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.spaceMd
            Layout.rightMargin: Theme.spaceMd
            Layout.bottomMargin: Theme.spaceMd
            spacing: Theme.spaceXs
            RowLayout {
                Layout.fillWidth: true
                visible: shell.hasProject
                spacing: Theme.spaceXs
                Text {
                    Layout.fillWidth: true
                    text: shell.projectDirty ? qsTr("Unsaved changes") : qsTr("Saved")
                    color: shell.projectDirty ? Theme.warningText : Theme.textMuted
                    font.pixelSize: Theme.fontMeta
                    elide: Text.ElideRight
                }
                EchoIconButton {
                    objectName: "undoAssistantProject"
                    source: "qrc:/EchoDesktop/icons/undo.svg"
                    toolTipText: qsTr("Undo")
                    focusPolicy: Qt.TabFocus
                    enabled: dock.editSurface.canUndo && !shell.editingBusy
                    onClicked: dock.editSurface.undo()
                }
                EchoIconButton {
                    objectName: "redoAssistantProject"
                    source: "qrc:/EchoDesktop/icons/redo.svg"
                    toolTipText: qsTr("Redo")
                    focusPolicy: Qt.TabFocus
                    enabled: dock.editSurface.canRedo && !shell.editingBusy
                    onClicked: dock.editSurface.redo()
                }
                EchoIconButton {
                    objectName: "saveAssistantProject"
                    source: "qrc:/EchoDesktop/icons/save.svg"
                    toolTipText: qsTr("Save project")
                    focusPolicy: Qt.TabFocus
                    enabled: shell.canSaveProject
                    onClicked: shell.saveProject(false)
                }
                EchoIconButton {
                    objectName: "openAssistantProject"
                    source: "qrc:/EchoDesktop/icons/folder.svg"
                    toolTipText: qsTr("Open project…")
                    focusPolicy: Qt.TabFocus
                    enabled: !shell.processing
                    onClicked: shell.openExistingProject()
                }
            }
            Text {
                Layout.fillWidth: true
                visible: !!dock.notice || !!waveAssistant.error
                text: dock.notice || dock.errorLabel(waveAssistant.error)
                wrapMode: Text.Wrap
                color: Theme.warningText
                font.pixelSize: Theme.fontMeta
            }
            Item {
                objectName: "waveComposerSurface"
                Layout.fillWidth: true
                implicitHeight: composerContents.implicitHeight + 2 * Theme.spaceSm

                Rectangle {
                    anchors.fill: parent
                    radius: Theme.cardRadius
                    color: Theme.panelRaised
                    border.color: composer.activeFocus || picker.expanded ? Theme.focusRing : Theme.border
                }

                ColumnLayout {
                    id: composerContents
                    anchors.fill: parent
                    anchors.margins: Theme.spaceSm
                    spacing: Theme.spaceXs

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spaceXs
                        Layout.rightMargin: Theme.spaceXs
                        spacing: Theme.spaceSm
                        EchoSegmentedControl {
                            model: shell.multitrack ? [qsTr("Project"), qsTr("Selection"), qsTr("Music re-cut")]
                                : [qsTr("Project"), qsTr("Selection")]
                            currentIndex: dock.musicScope ? 2 : dock.wholeProject ? 0 : 1
                            onActivated: index => {
                                dock.musicOnly = index === 2;
                                dock.wholeProject = index !== 1;
                            }
                        }
                        Item { Layout.fillWidth: true }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.leftMargin: Theme.spaceXs
                        Layout.rightMargin: Theme.spaceXs
                        visible: dock.editor.hasAsset || shell.multitrack
                        spacing: Theme.spaceXs
                        Text {
                            Layout.fillWidth: true
                            text: dock.musicScope ? qsTr("Score metadata only")
                                : dock.contextRange ? Timecode.format(dock.contextRange.start) + " – " + Timecode.format(dock.contextRange.end)
                                : shell.multitrack ? qsTr("%1 tracks · %2 selected clips").arg(assembly.tracks.length).arg(assembly.selectionCount)
                                : editor.hasAsset ? SoundSemantics.sourceTitle(editor.asset) : ""
                            elide: Text.ElideMiddle
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSection
                            renderType: Theme.controlTextRenderType
                            textFormat: Text.PlainText
                        }
                        EchoIconButton {
                            objectName: "revealAssistantSelection"
                            visible: !!dock.contextRange
                            enabled: !shell.processing
                            buttonSize: Theme.smallControlHeight
                            iconSize: 14
                            source: "qrc:/EchoDesktop/icons/fit-selection.svg"
                            toolTipText: qsTr("Show selection in timeline")
                            focusPolicy: Qt.TabFocus
                            onClicked: {
                                if (shell.multitrack) assembly.fitSelection();
                                else editor.timeline.fitSelection();
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        visible: dock.choosingRangeTarget
                        spacing: Theme.spaceXs
                        Text {
                            text: qsTr("Edit target")
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSection
                            renderType: Theme.controlTextRenderType
                        }
                        EchoComboBox {
                            objectName: "assistantRangeTarget"
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            implicitHeight: Theme.compactControlHeight
                            model: dock.rangeTargets
                            textRole: "label"
                            selectionIndex: assembly.timelineEditSelection
                                ? dock.rangeTargets.findIndex(target => target.clipId === assembly.timelineEditSelection.clip_id) : -1
                            enabled: dock.rangeTargets.length > 0 && !shell.processing
                            displayText: {
                                const target = dock.rangeTargets[selectionIndex];
                                return target ? target.label : dock.rangeTargets.length
                                    ? qsTr("Choose a clip") : qsTr("No clip covers this range");
                            }
                            Accessible.name: qsTr("Edit target")
                            Accessible.description: displayText
                            onActivated: index => {
                                const target = dock.rangeTargets[index];
                                if (target)
                                    assembly.selectClip(target.trackIndex, target.clipId, 0, false);
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        visible: !dock.musicScope
                        spacing: Theme.spaceSm
                        EchoCheckBox {
                            text: qsTr("Include text")
                            checked: dock.includeTranscript
                            onToggled: dock.includeTranscript = checked
                            font.pixelSize: Theme.fontSection
                            ToolTip.visible: hovered
                            ToolTip.text: qsTr("Include existing transcription text in the selected provider conversation.")
                        }
                        EchoCheckBox {
                            visible: shell.multitrack && !dock.wholeProject && assembly.selectedClipIds.length > 0
                            text: qsTr("Measure dialogue")
                            checked: dock.measureDialogue
                            enabled: !shell.processing
                            onToggled: dock.measureDialogue = checked
                            font.pixelSize: Theme.fontSection
                            ToolTip.visible: hovered
                            ToolTip.text: qsTr("Measure selected clips locally and include level summaries in the conversation.")
                        }
                        Item { Layout.fillWidth: true }
                    }

                    ScrollView {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.max(50, Math.min(112, composer.contentHeight + composer.topPadding + composer.bottomPadding))
                        contentWidth: availableWidth
                        clip: true
                        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                        TextArea {
                            id: composer
                            objectName: "waveConversationComposer"
                            placeholderText: qsTr("Describe the edit you want…")
                            wrapMode: TextEdit.Wrap
                            font.pixelSize: Theme.fontReading
                            renderType: Theme.controlTextRenderType
                            color: Theme.textPrimary
                            placeholderTextColor: Theme.textMuted
                            leftPadding: Theme.spaceXs + 2
                            rightPadding: Theme.spaceXs + 2
                            topPadding: Theme.spaceXs + 2
                            bottomPadding: Theme.spaceXs
                            background: Item {}
                            Keys.onPressed: event => {
                                if (event.key === Qt.Key_Return && (event.modifiers & (Qt.ControlModifier | Qt.MetaModifier))) {
                                    dock.send();
                                    event.accepted = true;
                                }
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXs
                        WaveAssistantModelPicker {
                            id: picker
                            assistant: waveAssistant
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            popupWidth: composerContents.width - Theme.spaceXs
                        }
                        BusyIndicator {
                            visible: !!waveAssistant.loadingModelProvider || dialogueAnalysis.running
                            running: visible
                            implicitWidth: 17
                            implicitHeight: 17
                        }
                        EchoIconButton {
                            objectName: "sendWaveConversation"
                            source: waveAssistant.busy ? "qrc:/EchoDesktop/icons/stop.svg" : "qrc:/EchoDesktop/icons/send.svg"
                            toolTipText: waveAssistant.busy ? qsTr("Stop") : qsTr("Send")
                            enabled: waveAssistant.busy || picker.usable && composer.text.trim().length > 0 && !shell.processing
                            focusPolicy: Qt.TabFocus
                            buttonSize: Theme.controlHeight
                            iconSize: waveAssistant.busy ? 14 : Theme.controlIconSize
                            cornerRadius: buttonSize / 2
                            primary: true
                            onClicked: waveAssistant.busy ? waveAssistant.cancel() : dock.send()
                        }
                    }
                }
            }
        }
    }
    Item {
        id: reviewSurface
        anchors.fill: parent
        anchors.topMargin: Theme.workbenchBarHeight
    }
}
