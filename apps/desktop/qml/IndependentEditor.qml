//! A document-oriented shell over the shared single-source and multitrack editors.
//! It never constructs Library browsing, scanning, or automatic analysis surfaces.
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import EchoDesktop
import "WaveAssistantEdits.js" as AssistantEdits
import "WaveRoughCut.js" as RoughCut
import "WaveSceneTransition.js" as SceneTransition

ApplicationWindow {
    id: window
    width: 1500; height: 900
    minimumWidth: 1240; minimumHeight: 720
    visible: true
    readonly property bool showingStartPage: assets.length === 0
    color: showingStartPage ? Theme.panel : Theme.window
    readonly property string projectFileName: independentEditor.projectPath ? independentEditor.projectPath.split("/").pop() : ""
    title: hasProject
        ? (projectFileName || qsTr("Untitled project")) + (projectDirty ? " *" : "") + " — " + qsTr("Wave · Audio editing")
        : qsTr("Wave · Audio editing")
    flags: Qt.Window | Qt.ExpandedClientAreaHint | Qt.NoTitleBarBackgroundHint
    palette.window: window.color
    palette.windowText: Theme.textPrimary
    palette.text: Theme.textPrimary
    palette.base: Theme.control
    palette.button: Theme.buttonSurface
    palette.buttonText: Theme.textPrimary
    palette.highlight: Theme.accent
    palette.highlightedText: Theme.accentText
    readonly property bool roughCutValidation: waveAssistantTestCase.startsWith("rough-cut-")
    readonly property bool collaborationValidation: waveAssistantTestCase.startsWith("collaboration-")
    readonly property bool mixLoudnessValidation: waveAssistantTestCase.startsWith("mix-loudness-")
    readonly property bool liveDynamicsValidation: waveAssistantTestCase.startsWith("mix-live-dynamics")
    readonly property bool mixerDynamicsValidation: waveAssistantTestCase === "mixer-dynamics"
    readonly property bool mixerValidation: waveAssistantTestCase === "mixer-workflow"
    readonly property bool faderValidation: waveAssistantTestCase.startsWith("mix-fader-")
    readonly property bool interviewValidation: waveAssistantTestCase.startsWith("interview-")
    readonly property bool dialogueValidation: waveAssistantTestCase.startsWith("dialogue-")
    readonly property bool deliveryValidation: waveAssistantTestCase.startsWith("delivery-")
    readonly property bool speedValidation: waveAssistantTestCase.startsWith("clip-speed-")
    readonly property bool sceneValidation: waveAssistantTestCase.startsWith("scene-")
    readonly property bool videoReferenceValidation: waveAssistantTestCase === "video-reference"
        || waveAssistantTestCase === "video-reference-source"
        || waveAssistantTestCase === "video-reference-performance"
    readonly property bool waveformLoadValidation: waveAssistantTestCase === "waveform-load"
        || waveAssistantTestCase === "waveform-switch"
    readonly property bool sourceRealtimeValidation: waveAssistantTestCase.startsWith("source-realtime")
        || waveAssistantTestCase.startsWith("source-gain-timing")
    readonly property string independentSmokeReport: mixLoudnessValidation ? loudnessSmoke.reportJson : faderValidation ? faderSmoke.reportJson : sourceRealtimeValidation ? sourceRealtimeSmoke.reportJson : waveformLoadValidation ? waveformLoadSmoke.reportJson : videoReferenceValidation ? videoReferenceSmoke.reportJson : sceneValidation ? sceneSmoke.reportJson : collaborationValidation ? collaborationSmoke.reportJson : roughCutValidation ? roughCutSmoke.reportJson : deliveryValidation ? deliverySmoke.reportJson : dialogueValidation ? dialogueSmoke.reportJson : speedValidation ? speedSmoke.reportJson : interviewValidation ? interviewSmoke.reportJson : liveDynamicsValidation ? liveDynamicsSmoke.reportJson : mixerDynamicsValidation ? dynamicsSmoke.reportJson : mixerValidation ? mixerSmoke.reportJson : waveAudioEditValidation ? audioEditSmoke.reportJson : waveAssistantValidation ? assistantSmoke.reportJson : waveVoxValidationPhase ? voxSmoke.reportJson : independentHandoffValidation ? handoffSmoke.reportJson : independentDisclosureValidation ? disclosureSmoke.reportJson : independentClickValidation ? clickSmoke.reportJson : independentAiValidation ? aiSmoke.reportJson : smoke.reportJson
    readonly property int independentSmokeStage: mixLoudnessValidation ? loudnessSmoke.stage : faderValidation ? faderSmoke.stage : sourceRealtimeValidation || waveformLoadValidation ? 0 : videoReferenceValidation ? videoReferenceSmoke.stage : sceneValidation ? sceneSmoke.stage : collaborationValidation ? collaborationSmoke.stage : roughCutValidation ? roughCutSmoke.stage : deliveryValidation ? deliverySmoke.stage : dialogueValidation ? dialogueSmoke.stage : speedValidation ? speedSmoke.stage : interviewValidation ? interviewSmoke.stage : liveDynamicsValidation ? liveDynamicsSmoke.stage : mixerDynamicsValidation ? dynamicsSmoke.stage : mixerValidation ? mixerSmoke.stage : waveAudioEditValidation ? audioEditSmoke.stage : waveAssistantValidation ? assistantSmoke.stage : waveVoxValidationPhase ? voxSmoke.stage : independentHandoffValidation ? handoffSmoke.stage : independentDisclosureValidation ? disclosureSmoke.stage : independentClickValidation ? clickSmoke.stage : independentAiValidation ? aiSmoke.stage : smoke.stage
    property string independentSmokeCapturePath: ""
    property bool independentSmokeCaptureSucceeded: false
    IndependentWaveformLoadSmoke {
        id: waveformLoadSmoke
        shell: window
        editor: editor
        fixtureRoot: window.waveformLoadValidation ? independentSmokeRoot : ""
        rapidSwitch: waveAssistantTestCase === "waveform-switch"
    }
    IndependentSourceRealtimeSmoke {
        id: sourceRealtimeSmoke
        shell: window
        editor: editor
        fixtureRoot: window.sourceRealtimeValidation ? independentSmokeRoot : ""
        parallelExport: waveAssistantTestCase.endsWith("-export")
        inputSpacingMicros: waveAssistantTestCase.startsWith("source-gain-timing") ? 18000 : 0
    }
    IndependentMixFaderSmoke {
        id: faderSmoke
        shell: window
        assembly: assembly
        fixtureRoot: window.faderValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
    }
    IndependentVideoReferenceSmoke {
        id: videoReferenceSmoke
        shell: window
        editor: editor
        assembly: assembly
        showAction: showPictureAction
        previewPanel: picturePanel
        openFromEditedVideo: waveAssistantTestCase !== "video-reference"
        measurePerformance: waveAssistantTestCase === "video-reference-performance"
        fixtureRoot: window.videoReferenceValidation ? independentSmokeRoot : ""
    }
    IndependentSceneSmoke {
        id: sceneSmoke
        shell: window
        assembly: assembly
        review: externalReview
        dock: assistantDock
        fixtureRoot: window.sceneValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
    }
    IndependentClipSpeedSmoke {
        id: speedSmoke
        shell: window
        assembly: assembly
        dialog: clipSpeedDialog
        fixtureRoot: window.speedValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
    }
    IndependentInterviewSmoke {
        id: interviewSmoke
        shell: window
        assembly: assembly
        savePicker: saveDialog
        fixtureRoot: window.interviewValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
    }
    IndependentDialogueSmoke {
        id: dialogueSmoke
        shell: window
        assembly: assembly
        review: externalReview
        fixtureRoot: window.dialogueValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
        fixture: waveDialogueFixture
    }
    IndependentDeliverySmoke {
        id: deliverySmoke
        shell: window
        assembly: assembly
        singleEditor: editor
        fixtureRoot: window.deliveryValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
    }
    AssemblyLoudnessSmoke {
        id: loudnessSmoke
        shell: window
        assembly: assembly
        fixtureRoot: window.mixLoudnessValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
    }
    AssemblyLiveDynamicsSmoke {
        id: liveDynamicsSmoke
        shell: window
        assembly: assembly
        fixtureRoot: window.liveDynamicsValidation ? independentSmokeRoot : ""
        longProject: waveAssistantTestCase.endsWith("-long")
        reopening: independentSmokeReopen
    }
    AssemblyDynamicsSmoke {
        id: dynamicsSmoke
        shell: window
        assembly: assembly
        fixtureRoot: window.mixerDynamicsValidation ? independentSmokeRoot : ""
        reopening: independentSmokeReopen
    }
    AssemblyMixerSmoke {
        id: mixerSmoke
        shell: window
        assembly: assembly
        fixtureRoot: window.mixerValidation ? independentSmokeRoot : ""
        reopening: independentSmokeReopen
    }
    IndependentEditorSmoke { id: smoke; shell: window; editor: editor; assembly: assembly; fixtureRoot: window.mixLoudnessValidation || window.faderValidation || window.sourceRealtimeValidation || window.waveformLoadValidation || window.videoReferenceValidation || window.sceneValidation || window.collaborationValidation || window.deliveryValidation || window.dialogueValidation || window.speedValidation || window.interviewValidation || window.mixerValidation || window.mixerDynamicsValidation || window.liveDynamicsValidation || waveAudioEditValidation || waveAssistantValidation || waveVoxValidationPhase || independentHandoffValidation || independentDisclosureValidation || independentAiValidation || independentClickValidation ? "" : independentSmokeRoot; reopening: independentSmokeReopen }
    IndependentAudioEditSmoke { id:audioEditSmoke; shell:window;editor:editor;assembly:assembly;repairDialog:audioEditDialog;fixtureRoot:waveAudioEditValidation?independentSmokeRoot:"";kind:waveAudioEditValidation;reopening:independentSmokeReopen }
    IndependentAssistantSmoke { id: assistantSmoke; shell:window; editor:editor; assembly:assembly; generationMenu:emptyGenerationMenu; timelineReview:externalReview; testCase:waveAssistantTestCase; fixtureRoot:waveAssistantValidation && !window.sceneValidation && !window.dialogueValidation && !window.roughCutValidation && !window.collaborationValidation && !window.interviewValidation?independentSmokeRoot:""; provider:waveAssistantValidation; requestedModel:waveAssistantTestModel; requestedEffort:waveAssistantTestEffort; reopening:independentSmokeReopen }
    IndependentAiSmoke { id: aiSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentAiValidation && !independentClickValidation && !independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    IndependentHandoffSmoke { id: handoffSmoke; shell: window; editor: editor; fixtureRoot: independentHandoffValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    IndependentVoxDubbingSmoke {id:voxSmoke;shell:window;assembly:assembly;dubbing:dubbingDialog;fixtureRoot:independentSmokeRoot;mode:waveVoxValidationMode;phase:waveVoxValidationPhase}
    VoxDubbingDialog { id: dubbingDialog; workspace: assembly; shell: window }
    WaveRhythmCueDialog { id: rhythmDialog; workspace: assembly; shell: window }
    IndependentRhythmCueSmoke {
        id: collaborationSmoke
        shell: window; assembly: assembly; rhythm: rhythmDialog; vox: dubbingDialog
        fixtureRoot: window.collaborationValidation ? independentSmokeRoot : ""
        phase: waveAssistantTestCase
    }
    readonly property bool canRepairAudio: multitrack ? !!assembly.timelineEditSelection
        : editor.hasAsset && !clipId && editor.asset.pathStatus !== "missing"
    function openAudioRepair(kind: string, start: var, end: var): bool {
        if (canRepairAudio && audioEditDialog.present(kind, start, end)) {
            notice = "";
            return true;
        }
        notice = qsTr("Select an audio source or a range within one timeline clip.");
        return false;
    }
    function openVoxResult(result: url): void {
        if (processing || !flushDrafts()) return;
        if (assets.length && !assembly.hasDocument) showMultitrack();
        else if (assembly.hasDocument) multitrack=true;
        if (assets.length && !assembly.hasDocument) {
            notice=qsTr("Open a multitrack project before importing a voice."); return;
        }
        dubbingDialog.presentStandalone(result);
    }
    property var assets: []
    property var selectedAsset: null
    property var clipAsset: null
    property string clipId: ""
    property bool multitrack: false
    property bool assistantVisible: false
    property bool projectDirty: false
    property var pendingDialogueRequest: null
    readonly property bool hasProject: !!independentEditor.projectPath || assets.length > 0 || assembly.hasDocument || projectDirty
    readonly property bool draftsRecoverable: !draftConflict && !editor.dirty && !assembly.dirty
    readonly property bool draftConflict: editor.projectRevisionConflict || editor.sourceRevisionConflict || assembly.revisionConflict
    readonly property string recoveryStatusText: draftConflict
        ? qsTr("Conflicting edits are only in this window. Keep it open until you resolve the conflict.")
        : !draftsRecoverable ? qsTr("Your latest edits have not been saved yet.")
                             : qsTr("Changes are recoverable. Save the project to keep a portable copy.")
    property bool ready: false
    property bool allowClose: false
    property bool closeAfterSave: false
    property bool returnHomeOnClose: false
    property string notice: ""
    GeneratedMaterialMenu {
        id: emptyGenerationMenu
        assemblyId: window.multitrack && assembly.hasDocument ? assembly.document.id : ""
        onMaterialAccepted: assetId => {
            window.refreshSources();
            if (window.multitrack) assembly.revealMaterial(assetId);
            else if (!window.clipId) window.selectedAsset=window.assets.find(asset=>asset.id===assetId)||window.selectedAsset;
        }
    }
    EchoSettingsDialog { id: settingsDialog }
    function openSettings(): void { settingsDialog.open(); }
    SourceDisclosureSmoke { id: disclosureSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    ClickRepairSmoke { id: clickSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentClickValidation && !independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    readonly property bool editingBusy: clipSpeedDialog.visible || externalReview.visible || roughCutReview.visible || waveExternalAudioEdit.running || waveExternalAudioEdit.accepting || audioEditDialog.visible || waveAudioEdit.running || waveAudioEdit.accepting || waveRecording.recording || waveRecording.requesting || waveAssistant.busy || dialogueAnalysis.running || generatedNarration.accepting || generatedSoundMaterial.accepting || clickAnalysis.running || selectionTranscription.running || independentEditor.busy || renderExporter.running || renderedSpectralWorkingCopy.running || assembly.processing || noiseProfile.running || !!rhythmCue.transfer
    readonly property bool processing: editingBusy || assembly.delivering
    readonly property bool canSaveProject: !editingBusy || (externalReview.visible && externalReview.canKeepDialogueReview)

    function assistantContext(scope: string, includeTranscript: bool, expectedBase: var): var {
        return AssistantEdits.context(window, editor, assembly, scope, includeTranscript,
            value => waveAssistant.fingerprint(value), expectedBase);
    }
    function roughCutTranscript(assetId: string): var {
        return RoughCut.sourceSegments(backend.selectionTranscripts(assetId), backend.transcriptsForAsset(assetId));
    }
    function rhythmMusicGrid(): var {
        const revision = assembly.document;
        if (assembly.dirty || !revision.revisionId || revision.tracks.some(track => track.clips.length > 1))
            return null;
        return rhythmCue.command("edit_grid", {project_id: revision.id, revision_id: revision.revisionId}).grid || null;
    }
    function assistantUsesRoughCut(proposal: var): bool {
        return !!proposal && proposal.mode === "multitrack" && !!proposal.edits && proposal.edits.length > 0
            && (proposal.edits.every(edit => edit.operation === "rough_cut")
                || (proposal.edits.length === 1 && proposal.edits[0].operation === "music_cut"));
    }
    function sendDialogueMessage(message: string): bool {
        if (processing || !multitrack || !flushDrafts())
            return false;
        const context = assistantContext("selection", false);
        if (!context || !context.selectedClips.length || context.selectedClips.length > 24) {
            notice = qsTr("Select up to 24 dialogue clips to measure.");
            return false;
        }
        pendingDialogueRequest = {message: message, base: context.base};
        if (!dialogueAnalysis.measure(assembly.document, context.selectedClips, context.selection || ({}))) {
            pendingDialogueRequest = null;
            return false;
        }
        return true;
    }
    Connections {
        target: dialogueAnalysis
        function onFinished(measurements: var, error: string): void {
            const request = window.pendingDialogueRequest;
            window.pendingDialogueRequest = null;
            if (!request)
                return;
            if (error) {
                window.notice = error;
                return;
            }
            const context = window.assistantContext("selection", false);
            if (!context || context.base !== request.base || window.draftConflict) {
                window.notice = qsTr("The dialogue selection changed during analysis.");
                return;
            }
            context.state.dialogueMeasurements = {
                domain: "Pinned source after its saved processing, before the clip and track mix gains",
                columns: ["timeline_start_ms", "timeline_end_ms", "rms_dbfs", "p20_short_rms_dbfs",
                    "p80_short_rms_dbfs", "peak_dbfs"],
                subwindow_ms: 20,
                clips: measurements
            };
            waveAssistant.send(request.message, context);
        }
    }
    function assistantUsesTimelineReview(proposal: var): bool {
        return !!proposal && (!!proposal.timeline_plan
            || (proposal.mode === "multitrack" && proposal.action === "neural_denoise"));
    }
    function assistantUsesVolumeReview(proposal: var): bool {
        return !!proposal && proposal.mode === "multitrack" && !!proposal.edits && proposal.edits.length > 0
            && proposal.edits.every(edit => edit.operation === "track_volume_point");
    }
    function assistantUsesSceneReview(proposal: var): bool {
        return !!proposal && proposal.mode === "multitrack" && !proposal.action && !proposal.timeline_plan
            && proposal.edits?.length === 1 && proposal.edits[0].operation === "scene_transition";
    }
    function assistantUsesClipReview(proposal: var): bool {
        return AssistantEdits.batchClipGains(proposal).length > 0 || assistantUsesDialogueReview(proposal);
    }
    function assistantUsesDialogueReview(proposal: var): bool {
        return !!proposal && !!proposal.edits && proposal.edits.length > 0
            && proposal.edits.every(edit => edit.operation === "dialogue_repair");
    }
    function resolveAssistantReview(id: string, proposal: var, state: string, result: var): bool {
        const resolved = waveAssistant.resolve(id, state, result && result.applied_clip_ids || [],
            result && result.applied_dialogue_ranges || []);
        if (resolved && assistantUsesDialogueReview(proposal))
            waveExternalAudioEdit.forgetDialogueReview(id);
        return resolved;
    }
    function startAssistantWorkflow(proposal: var, context: var): bool {
        switch (proposal.action) {
        case "transcribe":
            if (!editor.transcriptPanel.transcriptionRangeValid)
                return false;
            editor.transcriptFocus = true;
            editor.transcriptPanel.requestTranscription();
            return selectionTranscription.running;
        case "noise_profile":
            if (!context.selection)
                return false;
            editor.spectralFocus = true;
            editor.captureNoise(context.selection.startMs, context.selection.endMs);
            return noiseProfile.running;
        case "vox_dubbing":
            return dubbingDialog.present(proposal.action_text, proposal.scope);
        case "rhythm_cue":
            return rhythmDialog.present(proposal.action_text, proposal.scope, context.selection);
        case "analyze_output":
            if (loudnessAnalyzer.running)
                return false;
            editor.debugAnalyzeOutput();
            return loudnessAnalyzer.running;
        case "neural_denoise":
        case "speech_restore":
        case "separate_vocals": {
            const kind = proposal.action === "neural_denoise" ? "denoise"
                : proposal.action === "speech_restore" ? "restore" : "separate_vocals";
            const range = context.selection;
            return openAudioRepair(kind, range ? range.startMs : undefined, range ? range.endMs : undefined);
        }
        case "generate_narration":
            if (generatedNarration.running)
                return false;
            emptyGenerationMenu.presentProposal(proposal.action, proposal.action_text, proposal.duration_seconds);
            return emptyGenerationMenu.voiceDialog.visible;
        case "generate_sound":
        case "generate_music":
            if (generatedSoundMaterial.running)
                return false;
            emptyGenerationMenu.presentProposal(proposal.action, proposal.action_text, proposal.duration_seconds);
            return emptyGenerationMenu.soundMaterialDialog.visible;
        case "export":
            return exportAudio();
        }
        return false;
    }
    function assistantProposalIsCurrent(id: string, proposal: var, savedReview: var): bool {
        const pending=waveAssistant.exchanges.find(e=>e.id===id&&e.status==="completed"&&!e.resolution&&e.proposal);
        if (!pending || JSON.stringify(pending.proposal)!==JSON.stringify(proposal)) return false;
        const current=assistantContext(proposal.scope, assistantUsesRoughCut(proposal), proposal.base);
        if (!current || current.mode !== proposal.mode || draftConflict)
            return false;
        if (current.base !== proposal.base && assistantUsesDialogueReview(proposal)) {
            const saved = savedReview || JSON.parse(waveExternalAudioEdit.savedDialogueReview(id));
            if (!saved.state || saved.project_id !== assembly.document.id)
                return false;
            const revision = saved.state.proposal_revision_id || saved.revision_id;
            if (!Number.isSafeInteger(revision) || revision <= 0)
                return false;
            const original = backend.soundAssemblyAtRevision(assembly.document.id, revision);
            if (original.id !== assembly.document.id || original.revisionId !== revision
                || AssistantEdits.dialogueReviewInputs(original, proposal.edits)
                    !== AssistantEdits.dialogueReviewInputs(assembly.document, proposal.edits))
                return false;
            // Prove the proposal still describes the original selection, then
            // re-lint it against the live clips. Native adoption checks the new revision.
            current.base = AssistantEdits.assemblyBase(assembly, original, proposal.scope, current.selectedTracks,
                value => waveAssistant.fingerprint(value), proposal.base);
        }
        return current.base === proposal.base && waveAssistant.validate(id, current);
    }
    function assistantReviewSelection(): var {
        return { track: assembly.selectedTrackIndex, primary_clip: assembly.selectedClipId,
            clips: assembly.selectedClipIds.slice(), marker: assembly.selectedMarkerId,
            time_range: assembly.timeSelection, preview_range: assembly.previewSelection, playhead: assembly.playheadMillis };
    }
    function restoreAssistantReviewSelection(selection: var): bool {
        if (!selection || !Array.isArray(selection.clips) || !Number.isInteger(selection.track)
            || selection.track < -1 || selection.track >= assembly.tracks.length
            || typeof selection.primary_clip !== "string" || typeof selection.marker !== "string"
            || selection.clips.some(id => typeof id !== "string" || !assembly.clipLocation(id))
            || (selection.primary_clip && !selection.clips.includes(selection.primary_clip))
            || !Number.isFinite(selection.playhead) || selection.playhead < 0)
            return false;
        const range = selection.time_range;
        if (range && (!Number.isFinite(range.start) || !Number.isFinite(range.end)
            || range.start < 0 || range.end <= range.start || range.end > assembly.durationMillis))
            return false;
        assembly.selectedTrackIndex = selection.track;
        assembly.selectedClipId = selection.primary_clip;
        assembly.selectedClipIds = selection.clips;
        assembly.selectedMarkerId = selection.marker;
        assembly.timeSelection = range ? {start: range.start, end: range.end} : null;
        assembly.previewSelection = typeof selection.preview_range === "boolean" ? selection.preview_range : !!range;
        assembly.playheadMillis = selection.playhead;
        return true;
    }
    function applyAssistantProposal(id: string, proposal: var): bool {
        if (processing || !proposal || !flushDrafts()) return false;
        const dialogue = assistantUsesDialogueReview(proposal);
        const saved = dialogue ? JSON.parse(waveExternalAudioEdit.savedDialogueReview(id)) : ({});
        const state = dialogue && saved.project_id === assembly.document.id ? saved.state : null;
        if (!assistantProposalIsCurrent(id, proposal, saved)) {
            if (!state)
                return false;
            const previous = assistantReviewSelection();
            if (!restoreAssistantReviewSelection(state.selection))
                return false;
            if (!assistantProposalIsCurrent(id, proposal, saved)) {
                restoreAssistantReviewSelection(previous);
                return false;
            }
        }
        if (assistantUsesRoughCut(proposal))
            return roughCutReview.present(id, proposal);
        if (dialogue) {
            const proposalRevision = state ? state.proposal_revision_id || saved.revision_id : assembly.document.revisionId;
            return externalReview.presentDialogue(id, proposal, state, proposalRevision);
        }
        const clipGains = AssistantEdits.batchClipGains(proposal);
        if (clipGains.length)
            return externalReview.presentClipGains(id, proposal, clipGains);
        if (assistantUsesVolumeReview(proposal)) {
            const candidate = AssistantEdits.projectAssembly(assembly, proposal.edits);
            return !!candidate && externalReview.presentVolume(id, proposal, candidate);
        }
        if (assistantUsesSceneReview(proposal)) {
            const candidate = SceneTransition.project(assembly, proposal.edits[0].plan,
                () => backend.newAssemblyObjectId(), {wall: qsTr("Behind-wall voice"), room: qsTr("Room return")});
            return !!candidate && externalReview.presentScene(id, proposal, candidate);
        }
        if (assistantUsesTimelineReview(proposal)) {
            const context = window.externalMcpContext;
            if (!context || !context.selection)
                return false;
            const plan = proposal.timeline_plan || {
                start_ms: context.selection.start_ms, end_ms: context.selection.end_ms,
                operations: [{operation: "denoise"}]
            };
            return externalReview.present({
                job_id: id, assistant_id: id, project_id: context.project_id,
                revision_id: context.revision_id, clip_id: context.selection.clip_id,
                plan: plan
            });
        }
        if (proposal.action) {
            if (!startAssistantWorkflow(proposal, assistantContext(proposal.scope, false, proposal.base)))
                return false;
            waveAssistant.resolve(id, "started");
            return true;
        }
        return commitAssistantEdits(id, proposal, []);
    }
    function adoptAssistantVolume(id: string, proposal: var): bool {
        return assistantUsesVolumeReview(proposal) && assistantProposalIsCurrent(id, proposal)
            && commitAssistantEdits(id, proposal, []);
    }
    function adoptAssistantScene(id: string, proposal: var, candidate: var): bool {
        return !!candidate && assistantUsesSceneReview(proposal) && assistantProposalIsCurrent(id, proposal)
            && commitAssistantEdits(id, proposal, [], candidate);
    }
    function adoptAssistantClipGains(id: string, proposal: var, clipIds: var): bool {
        const targets = new Set(AssistantEdits.batchClipGains(proposal).map(gain => gain.clip_id));
        if (!clipIds.length || new Set(clipIds).size !== clipIds.length
            || !clipIds.every(clipId => targets.has(clipId)) || !assistantProposalIsCurrent(id, proposal))
            return false;
        return commitAssistantEdits(id, proposal, clipIds);
    }
    function commitAssistantEdits(id: string, proposal: var, clipIds: var, candidate: var): bool {
        const multitrackEdit=proposal.mode==="multitrack";
        const before=multitrackEdit?assembly.authoredJson(assembly.document):JSON.stringify(editor.adjustment.snapshot());
        const edits = clipIds.length ? proposal.edits.filter(edit => clipIds.includes(edit.clip_id)) : proposal.edits;
        const saved=multitrackEdit?AssistantEdits.applyAssembly(assembly,edits,candidate):AssistantEdits.applySource(editor,edits);
        if (!saved) return false;
        if (!waveAssistant.resolve(id,"applied",clipIds)) {
            const after=multitrackEdit?assembly.authoredJson(assembly.document):JSON.stringify(editor.adjustment.snapshot());
            if (before!==after) {
                if(multitrackEdit) assembly.undo(); else editor.undo();
            }
            return false;
        }
        return true;
    }
    Connections { target: waveAssistant; function onProjectChanged(){if(window.ready)window.projectDirty=true;} }

    readonly property var externalMcpContext: {
        if (!window.ready || !window.multitrack || !assembly.hasDocument)
            return null;
        return { project_id: assembly.document.id, revision_id: Number(assembly.document.revisionId),
            title: assembly.document.name, selection: assembly.timelineEditSelection,
            duration_ms: Math.round(assembly.durationMillis),
            tracks: assembly.tracks.map(track => ({ id: track.id, name: track.name })),
            available: window.draftsRecoverable && !window.processing };
    }
    onExternalMcpContextChanged: waveExternalMcp.publishContext(externalMcpContext || ({}))
    Connections {
        target: waveExternalMcp
        function onConnectionChanged(): void { waveExternalMcp.publishContext(window.externalMcpContext || ({})); }
        function onProposalRequested(proposal: var): void {
            if (!externalReview.present(proposal))
                waveExternalMcp.report(proposal.job_id, "failed", { error: "selection_changed_or_editor_busy" });
        }
    }

    function refreshSources(): void {
        const selectedId = selectedAsset ? selectedAsset.id : "";
        assets = backend.listAssets().filter(value => !value.assemblyId);
        selectedAsset = assets.find(value => value.id === selectedId) || assets[0] || null;
    }
    function importAudioFiles(files): void {
        if (window.flushDrafts()) streamImport.present(files);
    }
    function flushDrafts(): bool {
        contentItem.forceActiveFocus();
        return checkpointDrafts();
    }
    function checkpointDrafts(): bool {
        if (editor.dirty) editor.save();
        if (editor.dirty || editor.sourceRevisionConflict) return false;
        if (assembly.dirty && !assembly.checkpointRevision()) return false;
        return true;
    }
    function chooseSource(index: int): void {
        if (!flushDrafts()) return;
        clipId = ""; clipAsset = null;
        selectedAsset = assets[index] || null;
        multitrack = false;
    }
    function showMultitrack(): void {
        if (!flushDrafts()) return;
        clipId = ""; clipAsset = null;
        if (!assembly.hasDocument && assets.length) {
            assembly.loadRevision(backend.createSoundAssembly(qsTr("Untitled project"), assets.map(value => value.id), assets.length <= assembly.trackLimit ? "layered" : "sequence"));
            projectDirty = true;
            assembly.sourcesVisible = true;
        }
        multitrack = true;
    }
    function saveProject(saveAs: bool): bool {
        if (externalReview.visible)
            return externalReview.keepDialogueReview(saveAs);
        if (!canSaveProject || !flushDrafts()) return false;
        if (saveAs || !independentEditor.projectPath || !independentEditor.projectPath.toLowerCase().endsWith(".wave")) saveDialog.open();
        else saveProjectTo(independentEditor.projectUrl);
        return true;
    }
    function saveProjectTo(destination: url): void {
        checkpointTimelineView();
        independentEditor.saveProject(destination);
    }
    function checkpointTimelineView(): void {
        if (assembly.hasDocument) independentEditor.checkpointTimelineView(assembly.timelineView());
    }
    function openExistingProject(): void {
        if (!processing)
            projectDialog.open();
    }
    function exportAudio(): bool {
        if (processing || clipId)
            return false;
        if (multitrack)
            return assembly.exportMix();
        if (!editor.hasAsset || editor.asset.pathStatus === "missing")
            return false;
        editor.openExport();
        return editor.exportDialog.visible;
    }
    function requestClose(returnHome: bool): void {
        if (allowClose || closeDialog.visible || closeAfterSave) return;
        if (audioEditDialog.visible) { notice=qsTr("Finish reviewing your audio edit before closing."); return; }
        if (recordingDialog.visible) { notice=qsTr("Finish reviewing your recording before closing."); return; }
        if (processing) { notice = qsTr("Finish or cancel the current operation before closing."); return; }
        returnHomeOnClose = returnHome;
        contentItem.forceActiveFocus();
        if (projectDirty || editor.dirty || assembly.dirty) closeDialog.open();
        else finishClose();
    }
    function finishClose(): void {
        if (returnHomeOnClose && !independentEditor.launchEditor([])) return;
        assembly.historyDialog.close();
        independentEditor.finishSession();
        allowClose = true;
        Qt.callLater(() => window.close());
    }

    property bool videoReferenceVisible: false
    property bool videoReferenceCollapsed: false
    readonly property bool videoReferenceInSideRail: assistantVisible || showingStartPage
    readonly property string editedMediaPath: editor.hasAsset && editor.asset.pathStatus !== "missing"
        ? editor.asset.path : ""
    readonly property url editedVideoSource: videoReference?.editedVideoSource ?? ""
    readonly property bool videoReferenceMatchesEditedSource: editedVideoSource.toString().length > 0
        && videoReference.source.toString() === editedVideoSource.toString()
    readonly property bool videoReferenceOwnsPlayback: picturePanel.active
        && (multitrack ? assembly.playbackOwned && assembly.previewCurrent : editor.ownsActivePlayback())
    readonly property bool videoReferencePlaying: videoReferenceOwnsPlayback && player.playing && !player.buffering
    onEditedMediaPathChanged: videoReference?.probeEditedMedia(editedMediaPath)

    function videoReferencePosition(): real {
        if (multitrack)
            return videoReferencePlaying ? assembly.previewRangeStart + player.position : assembly.playheadMillis;
        const sourceTime = videoReferenceOwnsPlayback ? player.position : editor.adjustment.trimStartMillis;
        if (videoReferenceMatchesEditedSource)
            return sourceTime;
        const clip = clipId ? assembly.clipById(clipId) : null;
        return clip ? Math.max(0, clip.timelineStartMillis + sourceTime - clip.sourceStartMillis) : sourceTime;
    }

    function showVideoReference(): void {
        if (!videoReference)
            return;
        videoReferenceCollapsed = false;
        videoReferenceVisible = true;
    }

    function openVideoReference(file: url): void {
        if (!videoReference)
            return;
        videoReference.setSource(file);
        showVideoReference();
    }

    function toggleEditedVideoReference(): void {
        if (!editedVideoSource.toString().length)
            return;
        if (videoReferenceMatchesEditedSource && picturePanel.active)
            videoReferenceVisible = false;
        else
            openVideoReference(editedVideoSource);
    }

    WaveVideoReferencePanel {
        id: picturePanel
        parent: window.videoReferenceInSideRail ? sideRailVideoHost
            : window.multitrack ? assembly.videoReferenceHost : editor.videoReferenceHost
        anchors.fill: parent
        controller: videoReference
        visible: window.videoReferenceVisible
        active: window.visible && window.videoReferenceVisible && !collapsed
        collapsed: window.videoReferenceCollapsed
        readPosition: () => window.videoReferencePosition()
        playheadMillis: active ? window.videoReferencePosition() : 0
        audioPlaying: window.videoReferencePlaying
        onToggleRequested: window.videoReferenceCollapsed = !collapsed
        onCloseRequested: window.videoReferenceVisible = false
    }

    Component.onCompleted: {
        settingsDialog.uiPrefs = uiPrefs;
        settingsDialog.inferencePrefs = inferencePrefs;
        Theme.mode = uiPrefs.mode;
        refreshSources();
        assembly.refreshAssemblies();
        if (assembly.hasDocument) {
            multitrack = true;
            const view = independentEditor.savedTimelineView();
            if (view.assemblyId && view.assemblyId !== assembly.document.id
                    && assembly.assemblies.some(item => item.assemblyId === view.assemblyId)) {
                const saved = backend.soundAssembly(view.assemblyId);
                if (saved?.revisionId === view.revisionId) assembly.loadRevision(saved);
            }
            assembly.restoreTimelineView(view);
        }
        ready = true; projectDirty = assets.length > 0 && !independentEditor.projectPath;
    }
    onActiveChanged: if (active && ready && !assets.length) independentEditor.refreshRecentProjects()
    onClosing: close => {
        if (allowClose) return;
        close.accepted = false;
        requestClose(false);
    }
    Connections {
        target: uiPrefs
        function onModeChanged() { Theme.mode = uiPrefs.mode; }
    }
    Connections {
        target: backend
        function onAssetsChanged(): void { refreshSources(); }
        function onProjectContentChanged(): void { if (ready) projectDirty = true; }
        function onProcessingRecipesChanged(): void { if (ready) projectDirty = true; }
    }
    Connections {
        target: generatedNarration
        function onAccepted(): void { if (ready) projectDirty = true; }
    }
    Connections {
        target: generatedSoundMaterial
        function onAccepted(): void { if (ready) projectDirty = true; }
    }
    Connections {
        target: independentEditor
        function onAudioImported(ids): void {
            backend.refresh(); refreshSources();
            if (ids.length) selectedAsset = assets.find(value => value.id === ids[0]) || selectedAsset;
            if (multitrack && !assembly.hasDocument) showMultitrack();
            projectDirty = true;
        }
        function onProjectSaved(): void {
            projectDirty = false;
            if (closeAfterSave) { closeAfterSave = false; finishClose(); }
        }
        function onStateChanged(): void {
            if (closeAfterSave && !independentEditor.busy && independentEditor.errorText)
                closeAfterSave = false;
        }
    }
    Timer {
        id: recoveryTimer; interval: 1500
        onTriggered: {
            if (window.editingBusy || editor.adjustment.gestureActive) restart();
            else if (window.checkpointDrafts()) window.checkpointTimelineView();
        }
    }
    Shortcut { sequences: [StandardKey.Save]; onActivated: saveProject(false) }
    Shortcut { sequences: [StandardKey.SaveAs]; onActivated: saveProject(true) }
    Shortcut { sequences: [StandardKey.Open]; onActivated: audioDialog.open() }
    Shortcut { sequences: [StandardKey.New]; onActivated: independentEditor.launchEditor([]) }

    menuBar: MenuBar {
        Menu {
            title: qsTr("File")
            MenuItem { text: qsTr("New editing window"); onTriggered: independentEditor.launchEditor([]) }
            MenuItem { text: qsTr("Open audio…"); enabled: !window.processing; onTriggered: audioDialog.open() }
            MenuItem { text: qsTr("Record audio…"); enabled: !window.processing; onTriggered: recordingDialog.present() }
            MenuItem { text: qsTr("Open project…"); enabled: !window.processing; onTriggered: window.openExistingProject() }
            MenuItem {
                text: qsTr("Open reference video…")
                visible: !!videoReference
                onTriggered: videoDialog.open()
            }
            MenuItem {
                id: showPictureAction
                text: qsTr("Show reference video")
                visible: !!videoReference
                enabled: !!videoReference && videoReference.source.toString().length > 0
                onTriggered: window.showVideoReference()
            }
            MenuItem { text: qsTr("Import Vox clip…"); enabled: !window.processing; onTriggered: voxResultDialog.open() }
            MenuSeparator {}
            MenuItem { text: qsTr("Save project"); enabled: window.canSaveProject; onTriggered: window.saveProject(false) }
            MenuItem { text: qsTr("Save project as…"); enabled: window.canSaveProject; onTriggered: window.saveProject(true) }
            MenuItem { text: qsTr("Export audio…"); enabled: window.selectedAsset !== null && !window.processing; onTriggered: window.exportAudio() }
            MenuItem {
                text: qsTr("Export time selection…")
                enabled: window.multitrack && !!assembly.selectedTimeRange && !window.processing
                onTriggered: assembly.exportMix(assembly.selectedTimeRange)
            }
            MenuSeparator {}
            MenuItem { text: qsTr("Close project"); enabled: window.hasProject && !window.processing; onTriggered: window.requestClose(true) }
            MenuItem { text: qsTr("Close window"); onTriggered: window.close() }
            MenuSeparator {}
            MenuItem { text: qsTr("Settings"); onTriggered: window.openSettings() }
        }
        Menu {
            title: qsTr("Edit")
            MenuItem { text: qsTr("AI audio repair…"); enabled: window.canRepairAudio && !window.processing; onTriggered: window.openAudioRepair("denoise") }
            MenuItem {
                objectName: "externalCodexMenuItem"
                text: waveExternalMcp.connected ? qsTr("Disconnect external Codex") : qsTr("Connect external Codex…")
                enabled: !window.processing
                onTriggered: {
                    if (waveExternalMcp.connected) {
                        waveExternalMcp.disconnectCodex();
                        window.notice = "";
                    } else {
                        externalConnection.open();
                    }
                }
            }
            MenuSeparator {}
            MenuItem { text: qsTr("Copy clips"); enabled: window.multitrack && assembly.selectionCount > 0 && !window.editingBusy; onTriggered: assembly.copySelectedClips() }
            MenuItem { text: qsTr("Cut clips"); enabled: window.multitrack && assembly.selectionCount > 0 && assembly.totalClipCount() > assembly.selectionCount && !window.editingBusy; onTriggered: assembly.cutSelectedClips() }
            MenuItem { text: qsTr("Paste clips at playhead"); enabled: window.multitrack && assembly.canPasteClips && !window.editingBusy; onTriggered: assembly.pasteClips() }
        }
    }
    header: IndependentTitleBar {
        readonly property var activeEditor: window.multitrack ? assembly : editor
        hostWindow: window
        surfaceColor: window.showingStartPage ? Theme.transparent : Theme.chrome
        welcomePage: !window.hasProject
        projectFileName: window.projectFileName
        projectName: welcomePage ? "Wave"
            : window.multitrack && assembly.hasDocument ? assembly.document.name
            : window.projectFileName ? window.projectFileName.replace(/\.(wave|echo)$/i, "") : qsTr("Untitled project")
        dirty: window.projectDirty
        processing: window.processing
        editingBusy: window.editingBusy
        canSave: window.canSaveProject
        hasSource: window.selectedAsset !== null
        hasProject: window.hasProject
        multitrack: window.multitrack
        canUndo: activeEditor.canUndo
        canRedo: activeEditor.canRedo
        assistantVisible: window.assistantVisible
        projectStatus: window.projectDirty ? window.recoveryStatusText : ""
        onAssistantRequested: window.assistantVisible=!window.assistantVisible
        onSettingsRequested: window.openSettings()
        onUndoRequested: activeEditor.undo()
        onRedoRequested: activeEditor.redo()
        onWaveformRequested: if (window.flushDrafts()) { window.clipId = ""; window.multitrack = false; }
        onMultitrackRequested: window.showMultitrack()
        onOpenProjectRequested: window.openExistingProject()
        onCloseProjectRequested: window.requestClose(true)
        onSaveRequested: window.saveProject(false)
        onExportRequested: window.exportAudio()
    }
    ColumnLayout {
        anchors.fill: parent; spacing: 0
        RowLayout {
            Layout.fillWidth: true; Layout.fillHeight: true; spacing: 0
            StackLayout {
                Layout.fillWidth: true; Layout.fillHeight: true
                enabled: !independentEditor.busy
                currentIndex: window.showingStartPage ? 0 : window.multitrack ? 2 : 1
                IndependentEditorHome {
                    controller: independentEditor
                    onOpenAudioRequested: audioDialog.open()
                    onRecordRequested: recordingDialog.present()
                    onOpenProjectRequested: projectDialog.open()
                    onGenerationRequested: anchor => emptyGenerationMenu.popup(anchor, 0, anchor.height)
                }
                SoundEditingWorkspace {
                    id: editor
                    asset: window.clipId ? window.clipAsset : window.selectedAsset
                    projectClipId: window.clipId
                    projectSources: window.assets
                    waveWorkflowsAvailable: true
                    sourcePickerEnabled: !window.processing
                    sourceVideoAvailable: window.editedVideoSource.toString().length > 0
                    sourceVideoShowing: window.videoReferenceMatchesEditedSource && picturePanel.active
                    onSourceVideoRequested: window.toggleEditedVideoReference()
                    inspectorSpaceAvailable: !window.assistantVisible
                    videoReferenceHeight: window.videoReferenceVisible && !window.videoReferenceInSideRail
                        && !window.multitrack ? picturePanel.implicitHeight : 0
                    onInspectorSpaceRequested: window.assistantVisible = false
                    onProjectSourceRequested: sourceId => window.chooseSource(window.assets.findIndex(asset => asset.id === sourceId))
                    onImportSourceRequested: audioDialog.open()
                    onRecordSourceRequested: recordingDialog.present()
                    onAudioRepairRequested: window.openAudioRepair("denoise")
                    onDirtyChanged: if (dirty) { window.projectDirty = true; recoveryTimer.restart(); }
                    onReturnToProjectRequested: { if (window.flushDrafts()) { window.clipId = ""; window.multitrack = true; } }
                    onSourceRevisionReloaded: source => { window.selectedAsset = source; }
                    onProjectClipSaved: revision => assembly.acceptClipRevision(revision)
                    onProjectRevisionReloaded: revision => {
                        assembly.loadRevision(revision);
                        window.clipId = "";
                        window.clipAsset = null;
                        window.multitrack = true;
                    }
                    onShowMaterialRequested: assetId => {
                        if (!window.flushDrafts()) return;
                        if (window.clipId) {
                            window.clipId=""; window.multitrack=true;
                            assembly.revealMaterial(assetId);
                        } else {
                            window.refreshSources();
                            window.selectedAsset=window.assets.find(asset => asset.id===assetId) || window.selectedAsset;
                        }
                        editor.acceptedNarrationId="";
                    }
                }
                SoundAssemblyWorkspace {
                    id: assembly
                    deliveryController: assemblyDeliveryController
                    reviewSourceRange: roughCutReview.focusedSourceRange
                    musicReviewVisible: roughCutReview.visible && !!roughCutReview.musicEdit
                    waveActionsEnabled: !window.processing
                    inspectorSpaceAvailable: !window.assistantVisible
                    videoReferenceHeight: window.videoReferenceVisible && !window.videoReferenceInSideRail
                        && window.multitrack ? picturePanel.implicitHeight : 0
                    onInspectorSpaceRequested: window.assistantVisible = false
                    onRecordSourceRequested: recordingDialog.present()
                    onAudioRepairRequested: window.openAudioRepair("denoise")
                    onClipSpeedRequested: if (!window.processing && window.flushDrafts()) clipSpeedDialog.present()
                    onVoxDubbingRequested: if (!window.processing) dubbingDialog.present()
                    onRhythmCueRequested: if (!window.processing) rhythmDialog.present()
                    onDirtyChanged: if (dirty) { window.projectDirty = true; recoveryTimer.restart(); }
                    onEditClipRequested: function(asset, revision, clipId, openEffects) {
                        if (!window.flushDrafts()) return;
                        window.clipAsset = asset; window.clipId = clipId; editor.projectDocument = revision; window.multitrack = false;
                        if (openEffects) {
                            Qt.callLater(() => {
                                if (!window.multitrack && window.clipId === clipId)
                                    editor.openEffectCatalog();
                            });
                        }
                    }
                }
            }
            Rectangle {
                visible: sideRail.visible
                Layout.fillHeight: true
                implicitWidth: 1
                color: Theme.border
            }
            ColumnLayout {
                id: sideRail
                readonly property int railWidth: window.assistantVisible ? assistantDock.implicitWidth : Theme.editorInspectorWidth
                visible: window.assistantVisible || (window.videoReferenceInSideRail && window.videoReferenceVisible)
                Layout.fillWidth: false
                Layout.fillHeight: true
                Layout.preferredWidth: railWidth
                Layout.minimumWidth: railWidth
                Layout.maximumWidth: railWidth
                spacing: 0

                Item {
                    id: sideRailVideoHost
                    visible: window.videoReferenceVisible && window.videoReferenceInSideRail
                    Layout.fillWidth: true
                    Layout.preferredHeight: picturePanel.implicitHeight
                }
                WaveAssistantDock {
                    id: assistantDock
                    visible: window.assistantVisible
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    shell: window
                    editor: editor
                    assembly: assembly
                    onCloseRequested: window.assistantVisible = false
                }
                Rectangle {
                    visible: !window.assistantVisible
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    color: Theme.panelRaised
                }
            }
        }
        Rectangle {
            visible: independentEditor.busy || !!independentEditor.errorText || !!window.notice
                || window.draftConflict || (window.projectDirty && !window.draftsRecoverable)
            Layout.fillWidth: true
            implicitHeight: Math.max(Theme.compactControlHeight, statusText.implicitHeight + Theme.spaceSm)
            color: Theme.chrome
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.border
            }
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spaceMd
                anchors.rightMargin: Theme.spaceMd
                BusyIndicator { visible: independentEditor.busy; running: visible; implicitWidth: 22; implicitHeight: 22 }
                Text {
                    id: statusText
                    objectName: "independentEditorStatus"
                    Layout.fillWidth: true
                    text: window.draftConflict ? window.recoveryStatusText : independentEditor.errorText || window.notice
                        || (independentEditor.busy ? qsTr("Working on your project…") : window.recoveryStatusText)
                    wrapMode: Text.WordWrap
                    color: independentEditor.errorText || window.draftConflict ? Theme.warningText : Theme.textMuted
                    font.pixelSize: Theme.fontSection
                }
            }
        }
    }
    DropArea {
        anchors.fill: parent
        enabled: !window.processing
        onDropped: drop => {
            if (!drop.hasUrls) return;
            if (!window.flushDrafts()) return;
            window.importAudioFiles(drop.urls); drop.acceptProposedAction();
        }
    }
    WaveRecordingDialog { id:recordingDialog; shell:window; assembly:assembly }
    WaveAudioEditDialog { id:audioEditDialog; shell:window; workspace:assembly; editor:editor }
    ClipSpeedDialog { id: clipSpeedDialog; shell: window; workspace: assembly }
    WaveExternalReview { id: externalReview; shell: window; workspace: assembly }
    WaveRoughCutReview {
        id: roughCutReview
        shell: window
        workspace: assembly
        dockAnchor: assistantDock.reviewAnchor
    }
    IndependentRoughCutSmoke {
        id: roughCutSmoke; shell: window; assembly: assembly; review: roughCutReview; rhythm: rhythmDialog
        phase: waveAssistantTestCase; fixtureRoot: window.roughCutValidation ? independentSmokeRoot : ""
    }
    Dialog {
        id: externalConnection
        objectName: "externalCodexConnection"
        title: qsTr("Connect external Codex")
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(440, parent.width - 32)
        padding: Theme.spaceLg
        modal: true
        background: Rectangle {
            radius: Theme.dialogRadius
            color: Theme.panelRaised
            border.color: Theme.borderStrong
        }
        contentItem: ColumnLayout {
            spacing: Theme.spaceMd
            Label {
                Layout.fillWidth: true
                text: qsTr("Register Wave in Codex and share this window’s multitrack selection. You can listen to and apply proposals in Wave.")
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
            }
            Label {
                Layout.fillWidth: true
                visible: text.length > 0
                text: waveExternalMcp.error
                color: Theme.warningText
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSm
                Item { Layout.fillWidth: true }
                EchoButton { text: qsTr("Cancel"); ghost: true; onClicked: externalConnection.close() }
                EchoButton {
                    objectName: "connectExternalCodex"
                    text: qsTr("Connect to Codex")
                    onClicked: {
                        if (waveExternalMcp.connectCodex()) {
                            window.notice = qsTr("Wave is connected. Open a new Codex conversation to use the selected timeline clip.");
                            externalConnection.close();
                        }
                    }
                }
            }
        }
    }
    AudioStreamImportDialog { id:streamImport; onFilesReady:files=>independentEditor.importAudio(files) }
    FileDialog {
        id: audioDialog; title: qsTr("Open audio"); fileMode: FileDialog.OpenFiles
        nameFilters: [backend.audioFileFilter, qsTr("All files (*)")]
        onAccepted: window.importAudioFiles(selectedFiles)
    }
    FileDialog {
        id: projectDialog; title: qsTr("Open project"); fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Wave and Echo projects (*.wave *.echo)")]
        onAccepted: independentEditor.launchProject(selectedFile)
    }
    FileDialog {
        id: videoDialog
        title: qsTr("Open reference video")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Video files (*.mp4 *.mov *.m4v)"), qsTr("All files (*)")]
        onAccepted: window.openVideoReference(selectedFile)
    }
    FileDialog {
        id: voxResultDialog; title: qsTr("Open Vox result"); fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Vox result (result.json)")]
        onAccepted: window.openVoxResult(selectedFile)
    }
    FileDialog {
        id: saveDialog; title: qsTr("Save project"); fileMode: FileDialog.SaveFile
        nameFilters: [qsTr("Wave projects (*.wave)")]; defaultSuffix: "wave"
        onAccepted: window.saveProjectTo(selectedFile)
        onRejected: window.closeAfterSave = false
    }
    Dialog {
        id: closeDialog
        objectName: "closeProjectDialog"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(420, parent.width - 32)
        padding: Theme.spaceLg
        modal: true
        focus: true
        title: qsTr("Save this project before closing?")
        header: null
        footer: null
        onOpened: cancelClose.forceActiveFocus()
        background: Rectangle {
            radius: Theme.dialogRadius
            color: Theme.panelRaised
            border.color: Theme.borderStrong
        }
        Overlay.modal: Rectangle { color: Theme.dialogScrim }
        contentItem: ColumnLayout {
            spacing: Theme.spaceSm
            Text {
                Layout.fillWidth: true
                text: closeDialog.title
                color: Theme.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
                wrapMode: Text.WordWrap
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("The saved project includes your audio sources and editing state.")
                color: Theme.textSecondary
                font.pixelSize: Theme.fontBody
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spaceSm
                spacing: Theme.spaceSm
                EchoButton {
                    text: qsTr("Discard changes")
                    ghost: true
                    textColor: Theme.destructiveText
                    onClicked: {
                        closeDialog.close();
                        window.finishClose();
                    }
                }
                Item { Layout.fillWidth: true }
                EchoButton {
                    id: cancelClose
                    text: qsTr("Cancel")
                    ghost: true
                    onClicked: closeDialog.close()
                }
                EchoButton {
                    text: qsTr("Save project")
                    onClicked: {
                        closeDialog.close();
                        window.closeAfterSave = window.saveProject(false);
                    }
                }
            }
        }
    }
}
