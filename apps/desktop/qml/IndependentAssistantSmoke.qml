//! Opt-in packaged checks of native review and real provider workflows.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var editor
    required property var assembly
    required property var generationMenu
    required property var timelineReview
    required property string testCase
    readonly property bool timelineReviewCase: testCase === "timeline-review"
    readonly property bool dialogueReviewCase: testCase === "denoise-mix"
    readonly property bool importedReplacementCase: testCase === "sound-replace-material"
    readonly property bool soundReplacementCase: testCase === "sound-replace" || importedReplacementCase
    readonly property bool volumeReviewCase: testCase === "volume-automation"
    readonly property bool clipGainBatchCase: testCase === "clip-gain-batch"
    readonly property bool multitrackCase: testCase === "multitrack" || volumeReviewCase || clipGainBatchCase || soundReplacementCase
    readonly property bool generationSwitchCase: ["sound-provider-switch", "narration-provider-switch"].includes(testCase)
    readonly property bool narrationCase: ["narration", "narration-provider-switch"].includes(testCase)
    readonly property bool generationCase: generationSwitchCase || narrationCase || ["sound", "music"].includes(testCase)
    readonly property var generationDialog: narrationCase ? generationMenu.voiceDialog : generationMenu.soundMaterialDialog
    readonly property string generationAction: narrationCase ? "generate_narration" : testCase === "music" ? "generate_music" : "generate_sound"
    readonly property string generationText: narrationCase ? "你好，这是一段 Wave 配音测试。" : "One soft wooden door latch click in a quiet room. No music or speech."
    required property string fixtureRoot
    required property string provider
    required property string requestedModel
    required property string requestedEffort
    required property bool reopening
    property int stage: 0
    property int ticks: 0
    property string reportJson: ""
    property var facts: ({})
    property string startingSnapshot: ""
    property int reviewUndoBase: 0
    property int dialogueTrackIndex: -1
    property var unprocessedMix: null
    property var reviewedVolumeMix: null
    property var shortAuditionPeaks: []
    property int batchClipIndex: 0
    readonly property int denoiseStart: 2150
    readonly property int denoiseEnd: 6200
    readonly property int replacementStart: 2300
    readonly property int replacementEnd: 4700
    property bool materialImportRequested: false
    function require(value, message) {
        if (!value)
            throw new Error(message);
    }
    function dialogueAssetId() {
        const dialogue = shell.assets.find(asset => String(asset.path).endsWith("/Interview dialogue.wav"));
        return dialogue ? dialogue.id : "";
    }
    function prepareDialogueReview() {
        shell.showMultitrack();
        const assetId = dialogueAssetId();
        dialogueTrackIndex = assembly.tracks.findIndex(track => track.clips[0].assetId === assetId);
        require(assembly.tracks.length === 2 && dialogueTrackIndex >= 0, "two-track dialogue fixture missing");
        const bus = assembly.addMixBus();
        require(bus, "could not add the dialogue bus");
        assembly.setTrackOutput(dialogueTrackIndex, bus);
        assembly.setBusValue(0, "name", "Dialogue bus");
        assembly.setBusValue(0, "inserts", [{kind: "high_pass", enabled: true, cutoffHertz: 80}]);
        assembly.selectClip(dialogueTrackIndex, assembly.tracks[dialogueTrackIndex].clips[0].id);
        require(shell.flushDrafts(), "could not save the routed dialogue fixture");
        unprocessedMix = assembly.clone(assembly.document);
        startingSnapshot = assembly.authoredJson(assembly.document);
        reviewUndoBase = assembly.undoStack.length;
        independentEditor.saveProject("file://" + fixtureRoot + "/reference.wave");
        stage = 20;
    }
    function exportDialogueTestMix(fileName, revision, soloBed) {
        const snapshot = assembly.clone(revision);
        if (soloBed)
            snapshot.tracks.forEach((track, index) => track.solo = index !== dialogueTrackIndex);
        soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        soundAssemblyController.exportAssembly(snapshot, "file://" + fixtureRoot + "/" + fileName);
    }
    function step(): void {
        switch (stage) {
        case 0:
            if (independentEditor.busy || (!generationCase && !shell.assets.length))
                return;
            if (shell.assets.length)
                shell.chooseSource(0);
            else if (!generationCase)
                return;
            shell.assistantVisible = true;
            stage = 1;
            break;
        case 1:
            if (!editor.hasAsset && !generationCase)
                return;
            if (importedReplacementCase && !reopening && shell.assets.length < 3) {
                if (!materialImportRequested) {
                    shell.showMultitrack();
                    require(assembly.hasDocument && assembly.tracks.length === 2, "the project has no programme tracks");
                    materialImportRequested = true;
                    independentEditor.importAudio(["file://" + fixtureRoot + "/External air.wav"]);
                }
                require(!independentEditor.errorText, independentEditor.errorText);
                return;
            }
            if (reopening) {
                if (generationSwitchCase) {
                    require(shell.assets.length === 2, "both adopted sources must reopen in the portable project");
                    facts.sourceCount = shell.assets.length;
                } else if (generationCase) {
                    require(shell.assets.length >= 1, "accepted material not in portable project");
                    const entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                    require(entry && entry.resolution === "started" && entry.proposal.action === generationAction, "workflow launch record not restored");
                    facts.entry = entry;
                    facts.sourceCount = shell.assets.length;
                } else if (dialogueReviewCase) {
                    shell.showMultitrack();
                    require(assembly.totalClipCount() === 4 && !assembly.timeSelection, "restored dialogue timeline differs");
                    require(shell.assets.some(source => (source.sourceDisclosure.sources || []).some(item =>
                        item.audioEdit && item.audioEdit.kind === "denoise" && item.audioEdit.edge_transition.frames_per_edge === 720)),
                        "restored processed dialogue receipt is missing");
                    facts.reopened = true;
                } else if (soundReplacementCase) {
                    shell.showMultitrack();
                    const receipt = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                    require(assembly.totalClipCount() === 4 && assembly.durationMillis === 8000
                        && receipt && receipt.resolution === "applied", "generated replacement did not reopen");
                    facts.reopened = true;
                    exportDialogueTestMix("sound-reopened.wav", assembly.document, false);
                    stage = 78;
                    return;
                } else if (timelineReviewCase) {
                    shell.showMultitrack();
                    require(assembly.totalClipCount() === 5 && !assembly.timeSelection, "reviewed edit or transient range did not reopen correctly");
                    require(assembly.tracks[0].clips.some(clip => clip.timelineStartMillis === 1000 && clip.gainCentibels === -500),
                        "reviewed interval gain did not reopen");
                    facts.reopened = true;
                } else if (testCase === "restoration") {
                    require(editor.adjustment.deHumEnabled && editor.adjustment.compressorEnabled && editor.adjustment.editSegments.some(s => s.gainCentibels === -600), "restoration edits not restored");
                    facts.adjustment = editor.adjustment.snapshot();
                } else if (testCase === "multitrack") {
                    shell.showMultitrack();
                    require(assembly.tracks[0].gainCentibels === -450 && assembly.tracks[0].clips[0].panPercent === -25, "AI track and clip edits lost");
                    facts.track = assembly.tracks[0];
                } else if (volumeReviewCase) {
                    shell.showMultitrack();
                    const receipt = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                    require(receipt && receipt.resolution === "applied" && receipt.proposal.edits.length === 4,
                        "restored volume review receipt missing");
                    require(assembly.tracks[0].volumeAutomation.points.length === 4
                        && !assembly.tracks[1].volumeAutomation
                        && assembly.buses[0].volumeAutomation.points[1].gainCentibels === -450,
                        "restored track or bus automation differs");
                    facts.reopened = true;
                    exportDialogueTestMix("volume-reopened.wav", assembly.document, false);
                    stage = 47;
                    return;
                } else if (clipGainBatchCase) {
                    shell.showMultitrack();
                    const receipt = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                    require(receipt && receipt.resolution === "applied" && receipt.proposal.edits.length === 3,
                        "batch review receipt did not reopen");
                    const accepted = assembly.tracks.filter(track => track.name === "Dialogue A" || track.name === "Dialogue C");
                    require(receipt.applied_clip_ids.length === 2 && accepted.length === 2
                        && accepted.every(track => receipt.applied_clip_ids.includes(track.clips[0].id)),
                        "opened receipt includes the wrong subset");
                    require(assembly.tracks.every(track => track.clips[0].gainCentibels
                        === ({"Dialogue A": -600, "Dialogue C": -900}[track.name] || 0)),
                        "reopening changed an adopted or declined clip");
                    facts.reopened = true;
                    facts.appliedClipIds = receipt.applied_clip_ids;
                    exportDialogueTestMix("clip-gains-reopened.wav", assembly.document, false);
                    stage = 65;
                    return;
                } else if (testCase === "provider-switch") {
                    const turns = waveAssistant.exchanges;
                    require(turns.length === 2 && turns[0].provider === "codex" && turns[1].provider === "agy", "provider exchange history not restored");
                    require(turns[0].conversation_id === turns[1].conversation_id && turns.every(t => t.resolution === "applied"), "conversation continuity or adoption receipts lost");
                    require(editor.adjustment.gainCentibels === -450 && editor.adjustment.fadeOutMillis === 100, "second provider's edit not restored");
                    facts.entries = turns;
                } else if (provider === "clipboard") {
                    shell.showMultitrack();
                    require(assembly.totalClipCount() === 4, "pasted clips not restored");
                    facts.clipCount = assembly.totalClipCount();
                } else {
                    const entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                    require(entry && entry.resolution === "applied" && entry.turn_id, "conversation receipt not restored");
                    require(editor.adjustment.gainCentibels === -300 && editor.adjustment.fadeOutMillis === 100, "native edits not restored");
                    facts.entry = entry;
                }
                reportJson = JSON.stringify({
                    ok: true,
                    facts: facts
                });
                return;
            }
            if (generationSwitchCase) {
                require(shell.assets.length === 0, "isolated project should begin empty");
                facts.beforeSourceCount = 0;
                generationMenu.presentProposal(generationAction, generationText, 2);
                require(generationDialog.visible && !generationDialog.subscriptionSelected, "local generation must be the initial selection");
                stage = 6;
                return;
            }
            if (dialogueReviewCase) {
                prepareDialogueReview();
                return;
            }
            if (timelineReviewCase) {
                shell.showMultitrack();
                require(assembly.totalClipCount() === 1, "timeline review needs one input source");
                const original = assembly.tracks[0].clips[0].id;
                assembly.addTrack();
                assembly.addLibraryAsset(shell.assets[0], "material");
                const bus = assembly.addMixBus();
                assembly.setTrackOutput(1, bus);
                assembly.setTrackValue(1, "gainCentibels", -600);
                assembly.selectClip(0, original);
                assembly.seekTo(2000);
                assembly.splitSelectedClip();
                require(assembly.selectionCount === 2 && shell.flushDrafts(), "could not save the split and routed fixture");
                reviewUndoBase = assembly.undoStack.length;
                startingSnapshot = assembly.authoredJson(assembly.document);
                assembly.selectTimeRange(1900, 2100);
                require(!assembly.timelineEditSelection, "a range crossing the cut must remain ambiguous");
                assembly.selectTimeRange(1000, 1020);
                const context = shell.assistantContext("selection", false);
                require(context.selection.startMs === 1000 && context.selection.endMs === 1020, "AI context missed the time selection");
                assembly.seekTo(1750);
                require(shell.assistantContext("selection", false).base === context.base, "moving the transport invalidated the proposal");
                assembly.selectTimeRange(1000, 1021);
                require(shell.assistantContext("selection", false).base !== context.base, "changing the range did not invalidate the proposal");
                assembly.selectTimeRange(1000, 1020);
                require(assembly.authoredJson(assembly.document) === startingSnapshot
                    && assembly.undoStack.length === reviewUndoBase, "selecting a range added an edit");
                const target = shell.externalMcpContext;
                require(target.selection.clip_id === original && target.selection.start_ms === 1000
                    && target.selection.end_ms === 1020, "time selection missed its single overlapping clip");
                require(timelineReview.present({
                    job_id: backend.newAssemblyObjectId(), project_id: target.project_id,
                    revision_id: target.revision_id, clip_id: target.selection.clip_id,
                    plan: {start_ms: 1000, end_ms: 1020, operations: [{operation: "gain", delta_centibels: -500}]}
                }), "native timeline review did not open");
                stage = 15;
                return;
            }
            if (provider === "clipboard") {
                require(shell.assets.length === 2, "clipboard fixture needs two sources");
                shell.showMultitrack();
                require(assembly.hasDocument && assembly.totalClipCount() === 2, "assembly missing");
                assembly.selectAllClips();
                const old = assembly.authoredJson(assembly.document);
                const before = assembly.undoStack.length;
                assembly.copySelectedClips();
                require(assembly.canPasteClips && assembly.undoStack.length === before, "copy must be transient");
                assembly.seekTo(500);
                assembly.pasteClips();
                require(assembly.totalClipCount() === 4 && assembly.selectionCount === 2, "paste failed");
                require(assembly.tracks.every(t => t.clips.length === 2 && t.clips[1].timelineStartMillis === t.clips[0].timelineStartMillis + 500 && t.clips[1].assetId === t.clips[0].assetId && t.clips[1].adjustmentRevisionId === t.clips[0].adjustmentRevisionId && t.clips[1].id !== t.clips[0].id), "paste changed relative offsets or source pins");
                const pasted = assembly.authoredJson(assembly.document);
                require(assembly.undoStack.length === before + 1, "paste was not one undo");
                assembly.undo();
                require(assembly.authoredJson(assembly.document) === old, "paste undo differs");
                assembly.redo();
                require(assembly.authoredJson(assembly.document) === pasted, "paste redo differs");
                assembly.cutSelectedClips();
                require(assembly.totalClipCount() === 2, "cut failed");
                assembly.undo();
                require(assembly.authoredJson(assembly.document) === pasted, "cut undo differs");
                require(assembly.undoStack.length === before + 1, "cut required more than one undo");
                facts.clipCount = assembly.totalClipCount();
                facts.singleUndo = true;
                require(shell.flushDrafts(), "assembly checkpoint failed");
                independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
                stage = 4;
                return;
            }
            if (multitrackCase)
                shell.showMultitrack();
            if (clipGainBatchCase) {
                require(assembly.tracks.length === 4, "dialogue batch needs four tracks");
                assembly.mutate(next => {
                    for (const track of next.tracks) {
                        const clip = track.clips[0];
                        const name = assembly.sourceName(clip).replace(/\.wav$/i, "");
                        track.name = name;
                        const index = ["Dialogue A", "Dialogue B", "Dialogue C"].indexOf(name);
                        if (index >= 0) {
                            clip.timelineStartMillis = 1000 + index * 3000;
                            clip.sourceEndMillis = clip.sourceStartMillis + 2000;
                        }
                    }
                });
            }
            if (volumeReviewCase) {
                require(assembly.tracks.length === 2 && assembly.durationMillis === 8000, "volume fixture missing");
                assembly.setTrackValue(0, "name", "Background");
                assembly.setTrackValue(1, "name", "Dialogue");
                const bus = assembly.addMixBus();
                require(bus, "volume fixture bus missing");
                assembly.setTrackOutput(0, bus);
                assembly.applyVolumeAutomation(bus, {enabled: true, points: [
                    {timelineMillis: 0, gainCentibels: -150},
                    {timelineMillis: 8000, gainCentibels: -450}
                ]}, true);
            }
            if (soundReplacementCase) {
                require(assembly.tracks.length === 2 && assembly.durationMillis === 8000,
                    "generated replacement needs two eight-second sources");
                const room = shell.assets.find(asset => String(asset.path).endsWith("/Room bed.wav"));
                require(room, "room bed source is missing");
                dialogueTrackIndex = assembly.tracks.findIndex(track => track.clips[0].assetId === room.id);
                require(dialogueTrackIndex >= 0, "room bed is missing");
                const bus = assembly.addMixBus();
                require(bus, "replacement fixture bus is missing");
                assembly.setTrackValue(dialogueTrackIndex, "gainCentibels", -900);
                assembly.setTrackOutput(dialogueTrackIndex, bus);
                assembly.setBusValue(0, "gainCentibels", -200);
                assembly.selectClip(dialogueTrackIndex, assembly.tracks[dialogueTrackIndex].clips[0].id);
                assembly.selectTimeRange(replacementStart, replacementEnd);
            }
            require(shell.flushDrafts(), "draft checkpoint failed");
            startingSnapshot = multitrackCase
                ? assembly.authoredJson(assembly.document) : editor.hasAsset ? JSON.stringify(editor.adjustment.snapshot()) : "empty";
            if (volumeReviewCase || clipGainBatchCase || soundReplacementCase) unprocessedMix = assembly.copyAssembly(assembly.document);
            waveAssistant.loadModels(provider);
            stage = 2;
            break;
        case 2:
            if (waveAssistant.busy)
                return;
            const catalog = waveAssistant.models[provider];
            require(catalog && catalog.models.length, waveAssistant.modelErrors[provider] || "provider catalog empty");
            facts.models = catalog.models.map(row => ({
                        model: row.model,
                        reasoning: row.supportedReasoningEfforts
                    }));
            const row = requestedModel ? catalog.models.find(m => m.model === requestedModel) : catalog.models.find(m => m.isDefault) || catalog.models[0];
            require(row, "requested model is absent from actual catalog");
            const effort = requestedEffort || row.defaultReasoningEffort || "";
            waveAssistant.selectModel(provider, row.model, effort);
            const context = shell.assistantContext(soundReplacementCase ? "selection" : "project", false);
            require(context && context.mode === (multitrackCase
                ? "multitrack" : editor.hasAsset ? "waveform" : "empty"), "native context unavailable");
            facts.model = row.model;
            facts.effort = effort;
            facts.provider = provider;
            let prompt = "Inspect this current Wave project and stage exactly two edits: change the source gain to minus 3 dB (value -300 centibels) and set fades to 0 ms fade-in and 100 ms fade-out. Use the registered Wave editing tools. Do not change anything else. Respond briefly.";
            if (testCase === "multitrack")
                prompt = "Inspect the multitrack project, set the first track gain to -450 centibels and its first clip pan to -25. Stage exactly these two operations. Do not change anything else.";
            if (volumeReviewCase)
                prompt = "Read this multitrack project. Duck Background for the dialogue with exactly four track_volume_point operations on Background: start_ms 1000 value 0, 1500 value -900, 4000 value -900, and 4500 value 0. Keep the existing bus automation, routing, other track and fader values. Stage the points through Wave's tools for mix A/B.";
            if (clipGainBatchCase)
                prompt = "Level these three dialogue clips. Inspect the project and stage -6 dB for Dialogue A, +3 dB for Dialogue B and -9 dB for Dialogue C. Leave the room bed alone.";
            if (soundReplacementCase)
                prompt = importedReplacementCase
                    ? "Use External Air from the project materials to replace Room Bed inside the active selection. Leave all other clips as they are."
                    : "Replace Room Bed in the active selection with original, quiet ventilated room air. Leave all other clips as they are.";
            if (testCase === "restoration")
                prompt = "Stage exactly these three native Wave operations: local segment_gain on original milliseconds 1200–2200 with value -600; dehum at 60 Hz; compressor threshold -1800, ratio_tenths 30, attack_ms 10, release_ms 120, makeup 200. Inspect the current draft, use only these three editing tools.";
            if (generationCase)
                prompt = testCase === "narration" ? "Prepare local narration with exact text: 你好，这是 Wave 的配音测试。 Use wave_prepare_action generate_narration." : testCase === "music" ? "Prepare a short local background music candidate using generate_music with duration_seconds 2 and exact prompt: Soft sparse piano notes, no vocals." : "Prepare a local sound effect using generate_sound with duration_seconds 2 and exact prompt: Gentle wooden door closing, single latch click, no speech or music.";
            waveAssistant.send(prompt, context);
            stage = 3;
            break;
        case 3:
            if (waveAssistant.busy)
                return;
            const entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
            require(entry && entry.status === "completed" && entry.turn_id, entry ? entry.error : waveAssistant.error || "no provider response");
            facts.entry = entry;
            if (soundReplacementCase) {
                require(entry.proposal && entry.proposal.timeline_plan.operations.some(op => op.operation === "replace_sound"),
                    "chat did not stage a sound replacement");
                assembly.selectTimeRange(replacementStart + 1, replacementEnd);
                require(!shell.applyAssistantProposal(entry.id, entry.proposal), "a changed selection admitted the proposal");
                assembly.selectTimeRange(replacementStart, replacementEnd);
                reviewUndoBase = assembly.undoStack.length;
                require(shell.applyAssistantProposal(entry.id, entry.proposal), "chat could not open the replacement review");
                facts.staleSelectionRejected = true;
                stage = 70;
                return;
            }
            if (clipGainBatchCase) {
                require(entry.proposal && entry.proposal.edits.length === 3, "three clip gains were not staged");
                reviewUndoBase = assembly.undoStack.length;
                require(shell.applyAssistantProposal(entry.id, entry.proposal) && timelineReview.clipRows.length === 3,
                    "chat did not open the three-clip audition");
                timelineReview.adopt();
                require(timelineReview.visible && assembly.authoredJson(assembly.document) === startingSnapshot,
                    "the batch was applied before audition");
                timelineReview.audition("original", "");
                stage = 60;
                return;
            }
            if (volumeReviewCase) {
                require(entry.proposal && entry.proposal.edits.length === 4, "four volume points were not staged");
                require(assembly.authoredJson(assembly.document) === startingSnapshot, "provider mutated the saved curve");
                const expected = [[1000,0], [1500,-900], [4000,-900], [4500,0]];
                for (const [time, gain] of expected) {
                    require(entry.proposal.edits.some(point => point.operation === "track_volume_point"
                        && point.track_id === assembly.tracks[0].id && point.start_ms === time && point.value === gain),
                        "provider staged a point at the wrong time, level or track");
                }
                reviewUndoBase = assembly.undoStack.length;
                require(shell.applyAssistantProposal(entry.id, entry.proposal), "volume review did not open");
                require(timelineReview.mixReview && timelineReview.listeningToMix && !timelineReview.auditioned,
                    "volume review must require the two mixes");
                reviewedVolumeMix = timelineReview.details.proposed_mix;
                timelineReview.audition("original", "");
                stage = 40;
                return;
            }
            if (generationCase) {
                require(entry.proposal && entry.proposal.action === generationAction && entry.proposal.action_text, "native generation action not staged");
                require(!generationDialog.visible && !generationDialog.controller.running && !generationDialog.controller.candidates.length, "provider started generation before review");
                facts.beforeSourceCount = shell.assets.length;
                require(shell.applyAssistantProposal(entry.id, entry.proposal), "generation proposal not accepted");
                require(generationDialog.visible, "native candidate dialog not opened");
                require(waveAssistant.exchanges[waveAssistant.exchanges.length - 1].resolution === "started",
                    "opening the workflow claimed an applied edit");
                stage = 6;
                return;
            }
            if (testCase === "multitrack") {
                require(entry.proposal && entry.proposal.edits.length === 2, "two track and clip proposals missing");
                require(assembly.authoredJson(assembly.document) === startingSnapshot, "provider mutated assembly");
                const prior = assembly.undoStack.length;
                assembly.seekTo(1000);
                require(shell.applyAssistantProposal(entry.id, entry.proposal), "multitrack proposal rejected");
                require(assembly.tracks[0].gainCentibels === -450 && assembly.tracks[0].clips[0].panPercent === -25, "native multitrack edit mismatch");
                const applied = assembly.authoredJson(assembly.document);
                assembly.undo();
                require(assembly.authoredJson(assembly.document) === startingSnapshot && assembly.undoStack.length === prior, "multitrack edit requires more than one undo");
                assembly.redo();
                require(assembly.authoredJson(assembly.document) === applied, "multitrack redo differs");
                facts.singleUndo = true;
                facts.track = assembly.tracks[0];
                require(shell.flushDrafts(), "assembly checkpoint failed");
                independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
                stage = 4;
                return;
            }
            if (testCase === "restoration") {
                require(entry.proposal && entry.proposal.edits.length === 3, "restoration proposals missing");
                require(JSON.stringify(editor.adjustment.snapshot()) === startingSnapshot, "provider mutated draft");
                require(shell.applyAssistantProposal(entry.id, entry.proposal), "restoration proposal rejected");
                require(editor.adjustment.effectChain.includes(5) && editor.adjustment.deHumEnabled && editor.adjustment.deHumFundamentalHertz === 60, "dehum node missing");
                require(editor.adjustment.compressorEnabled && editor.adjustment.compressorMakeupCentibels === 200, "compression missing");
                const s = editor.adjustment.editSegments.find(s => s.sourceStartMillis === 1200 && s.sourceEndMillis === 2200);
                require(s && s.gainCentibels === -600, "segment gain missing");
                editor.undo();
                require(JSON.stringify(editor.adjustment.snapshot()) === startingSnapshot && !editor.canUndo, "restoration edit requires more than one undo");
                editor.redo();
                facts.singleUndo = true;
                facts.adjustment = editor.adjustment.snapshot();
                require(shell.flushDrafts(), "restoration checkpoint failed");
                independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
                stage = 4;
                return;
            }
            require(entry.proposal && entry.proposal.edits.length === 2, "provider did not stage the requested operations");
            require(JSON.stringify(editor.adjustment.snapshot()) === startingSnapshot, "provider changed native editor before acceptance");
            // Moving the selection must invalidate the saved review card.
            editor.timeline.exactTimeDialog.present(500, 1200);
            editor.timeline.exactTimeDialog.apply();
            require(!shell.applyAssistantProposal(entry.id, entry.proposal), "stale proposal applied");
            editor.timeline.clearTimeSelection();
            require(shell.applyAssistantProposal(entry.id, entry.proposal), "proposal rejected for the unchanged project");
            require(editor.adjustment.gainCentibels === -300 && editor.adjustment.fadeOutMillis === 100 && editor.adjustment.fadeInMillis === 0, "staged controls did not reach native editor");
            require(!shell.applyAssistantProposal(entry.id, entry.proposal), "one proposal was applied twice");
            require(editor.canUndo, "native undo missing");
            editor.undo();
            require(JSON.stringify(editor.adjustment.snapshot()) === startingSnapshot && !editor.canUndo, "proposal required more than one undo");
            editor.redo();
            require(editor.adjustment.gainCentibels === -300 && editor.adjustment.fadeOutMillis === 100, "redo lost proposed operations");
            facts.singleUndo = true;
            facts.staleRejected = true;
            facts.replayRejected = true;
            require(shell.flushDrafts(), "native edit checkpoint failed");
            if (testCase === "provider-switch") {
                facts.firstEntry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                waveAssistant.loadModels("agy");
                stage = 10;
                return;
            }
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 4;
            break;
        case 4:
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            if (volumeReviewCase) {
                exportDialogueTestMix("volume-original.wav", unprocessedMix, false);
                stage = 42;
                return;
            }
            if (provider === "clipboard" || generationCase || timelineReviewCase || dialogueReviewCase || testCase === "multitrack") {
                reportJson = JSON.stringify({
                    ok: true,
                    facts: facts
                });
                return;
            }
            facts.entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
            require(facts.entry.resolution === "applied", "applied receipt missing");
            editor.debugExport("file://" + fixtureRoot + "/assistant-edited.wav");
            stage = 5;
            break;
        case 5:
            if (renderExporter.running)
                return;
            require(renderExporter.hasResult, renderExporter.errorText || "export failed");
            facts.exportedPath = renderExporter.outputPath;
            reportJson = JSON.stringify({
                ok: true,
                facts: facts
            });
            break;
        case 40:
            if (timelineReview.preparingMix || !timelineReview.heardOriginal)
                return;
            require(!materialPlayer.errorText && materialPlayer.assemblyTrackPeaks.length === 2,
                "original audition did not play the complete mix");
            timelineReview.audition("edit", "");
            require(timelineReview.auditionStartMillis > 0 && materialPlayer.active,
                "switching mixes interrupted the device stream");
            stage = 41;
            break;
        case 41: {
            if (!timelineReview.auditioned)
                return;
            timelineReview.adopt();
            require(!timelineReview.visible && assembly.tracks[0].volumeAutomation.points.length === 4
                && assembly.undoStack.length === reviewUndoBase + 1, "volume adoption or undo is incorrect");
            const accepted = assembly.authoredJson(assembly.document);
            require(accepted === assembly.authoredJson(reviewedVolumeMix), "adopted curve differs from the audition");
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === startingSnapshot, "volume undo did not restore the original");
            assembly.redo();
            require(assembly.authoredJson(assembly.document) === accepted, "volume redo lost points");
            facts.samePositionAB = true;
            facts.singleUndo = true;
            require(shell.flushDrafts(), "volume checkpoint failed");
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 4;
            break;
        }
        case 42:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            exportDialogueTestMix("volume-proposed.wav", reviewedVolumeMix, false);
            stage = 43;
            break;
        case 43:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            soundAssemblyController.exportStems(assembly.document, "file://" + fixtureRoot + "/stems", true);
            stage = 44;
            break;
        case 44:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult && soundAssemblyController.stemCount === 2,
                soundAssemblyController.errorText || "missing bus or direct track");
            facts.stemsPath = soundAssemblyController.outputPath;
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        case 47:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        case 15:
            if (timelineReview.running)
                return;
            require(timelineReview.ready && timelineReview.listeningToMix && !timelineReview.auditioned,
                timelineReview.notice || "short candidate not ready for mixed audition");
            stage = 18;
            timelineReview.audition("original", timelineReview.details.input_path);
            break;
        case 16:
            if (timelineReview.preparingMix || materialPlayer.active)
                return;
            require(timelineReview.auditioned && shortAuditionPeaks.length === 2
                && shortAuditionPeaks.every(peak => peak.left > -65 && peak.right > -65),
                materialPlayer.errorText || "completed 20 ms audition was not recognized");
            facts.mixedTracks = shortAuditionPeaks.length;
            timelineReview.adopt();
            stage = 17;
            break;
        case 17: {
            if (timelineReview.accepting)
                return;
            require(!timelineReview.visible, timelineReview.notice || "short proposal not adopted");
            const clips = assembly.tracks[0].clips.slice().sort((a,b) => a.timelineStartMillis - b.timelineStartMillis);
            require(clips.length === 4 && clips[1].timelineStartMillis === 1000 && clips[1].sourceEndMillis - clips[1].sourceStartMillis === 20
                && clips[1].gainCentibels === -500 && clips.every((clip, index) => index === 1 || clip.gainCentibels === 0),
                "gain changed outside the selected 20 ms");
            require(assembly.undoStack.length === reviewUndoBase + 1, "native proposal should create one undo step");
            const applied = assembly.authoredJson(assembly.document);
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === startingSnapshot, "short proposal undo failed");
            assembly.redo();
            require(assembly.authoredJson(assembly.document) === applied, "short proposal redo failed");
            facts.auditionMillis = 20;
            facts.singleUndo = true;
            require(shell.flushDrafts(), "timeline proposal checkpoint failed");
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 4;
            break;
        }
        case 18:
            if (timelineReview.preparingMix || materialPlayer.active)
                return;
            require(timelineReview.heardOriginal && shortAuditionPeaks.length === 2
                && shortAuditionPeaks.every(peak => peak.left > -65 && peak.right > -65),
                timelineReview.notice || "baseline audition did not use the full mix");
            shortAuditionPeaks = [];
            stage = 16;
            timelineReview.audition("edit", timelineReview.details.edited_path);
            break;
        case 20: {
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            assembly.selectTimeRange(denoiseStart, denoiseEnd);
            const target = shell.externalMcpContext;
            require(target.selection && target.selection.start_ms === denoiseStart && target.selection.end_ms === denoiseEnd,
                "dialogue range changed before review");
            require(timelineReview.present({
                job_id: backend.newAssemblyObjectId(), project_id: target.project_id,
                revision_id: target.revision_id, clip_id: target.selection.clip_id,
                plan: {start_ms: denoiseStart, end_ms: denoiseEnd, operations: [{operation: "denoise"}]}
            }), "dialogue proposal did not open");
            stage = 21;
            break;
        }
        case 21:
            if (timelineReview.running)
                return;
            require(timelineReview.ready && timelineReview.listeningToMix && !timelineReview.auditioned,
                timelineReview.notice || "mixed denoise candidate missing");
            require(timelineReview.mixStartMillis === denoiseStart - 500 && timelineReview.mixEndMillis === denoiseEnd + 500,
                "denoise review needs context on both sides");
            require(shell.assets.length === 2 && assembly.authoredJson(assembly.document) === startingSnapshot,
                "candidate changed the project before approval");
            exportDialogueTestMix("proposal-mix.wav", timelineReview.details.proposed_mix, false);
            stage = 22;
            break;
        case 22:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            timelineReview.audition("original", timelineReview.details.input_path);
            stage = 23;
            break;
        case 23:
            if (timelineReview.preparingMix || !timelineReview.heardOriginal || materialPlayer.position < 600)
                return;
            require(materialPlayer.active && materialPlayer.assemblyTrackPeaks.length === 2
                && materialPlayer.assemblyTrackPeaks.every(peak => Math.max(peak.left, peak.right) > -75),
                materialPlayer.errorText || "the original mix did not play both tracks");
            materialPlayer.armAuditionContinuityCheck();
            timelineReview.audition("edit", timelineReview.details.edited_path);
            require(timelineReview.auditionStartMillis >= 600, "switching denoise mixes restarted playback");
            require(materialPlayer.active && timelineReview.playingRole === "original",
                "the original stopped before the denoised mix was ready");
            facts.comparisonPositionMillis = timelineReview.auditionStartMillis;
            stage = 24;
            break;
        case 24: {
            if (timelineReview.preparingMix || !timelineReview.auditioned)
                return;
            require(materialPlayer.assemblyTrackPeaks.length === 2
                && materialPlayer.assemblyTrackPeaks.every(peak => Math.max(peak.left, peak.right) > -75),
                materialPlayer.errorText || "the proposed mix did not play both tracks");
            const continuity = materialPlayer.finishAuditionContinuityCheck();
            require(continuity.switches === 1 && continuity.missing_frames === 0 && continuity.max_frame_delta === 0,
                "local denoise A/B broke audio continuity");
            facts.denoiseContinuity = continuity;
            facts.mixedTracks = materialPlayer.assemblyTrackPeaks.length;
            timelineReview.adopt();
            stage = 25;
            break;
        }
        case 25: {
            if (timelineReview.accepting)
                return;
            require(!timelineReview.visible && shell.assets.length === 3, timelineReview.notice || "denoise was not adopted");
            const track = assembly.tracks[dialogueTrackIndex];
            const clips = track.clips;
            const edited = clips.find(clip => clip.timelineStartMillis === denoiseStart);
            require(clips.length === 3 && edited && edited.assetId !== dialogueAssetId()
                && edited.sourceStartMillis === 0 && edited.sourceEndMillis === denoiseEnd - denoiseStart,
                "the denoised clip did not replace exactly the approved interval");
            require(JSON.stringify(assembly.tracks[1 - dialogueTrackIndex]) === JSON.stringify(unprocessedMix.tracks[1 - dialogueTrackIndex]),
                "the room-tone strip changed with the dialogue");
            const applied = assembly.authoredJson(assembly.document);
            require(assembly.undoStack.length === reviewUndoBase + 1, "denoise made multiple history steps");
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === startingSnapshot, "one undo did not restore the exact dry mix");
            assembly.redo();
            require(assembly.authoredJson(assembly.document) === applied && shell.flushDrafts(), "redo changed the approved mix");
            facts.singleUndo = true;
            exportDialogueTestMix("room-tone-before.wav", unprocessedMix, true);
            stage = 26;
            break;
        }
        case 26:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            exportDialogueTestMix("room-tone-after.wav", assembly.document, true);
            stage = 27;
            break;
        case 27:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 4;
            break;
        case 6:
            require(generationDialog.visible, "generation dialog closed");
            generationDialog.generatePreview();
            stage = 7;
            break;
        case 7:
            if (generationDialog.controller.running || generationDialog.controller.preparing)
                return;
            require(generationDialog.controller.candidates.length === 1, generationDialog.controller.errorText || "no real candidate");
            facts.generation = generationDialog.receipt;
            require(facts.generation.runtime.job.app_id === "wave", "generation is not authorized to Wave");
            require(facts.generation.runtime.job.state === "succeeded", "runtime generation did not succeed");
            if (generationSwitchCase) {
                const job = facts.generation.runtime.job;
                const expectedPlacement = facts.local ? "cloud" : "local";
                require(job.placement === expectedPlacement && job.constraints.fallback === "none", "unexpected route");
                if (expectedPlacement === "cloud") {
                    require(job.deployment === "openai_sound_subscription" && job.constraints.provider_access_class === "subscription", "subscription route missing");
                    require(job.constraints.placement === "cloud_only" && !job.constraints.offline_required, "explicit cloud constraints missing");
                    require(facts.generation.schema_version === 4 && facts.generation.subscription.frames > 0, "Sound provenance missing");
                } else {
                    require(job.constraints.offline_required && job.constraints.placement === "local_only", "local constraint missing");
                }
                facts[expectedPlacement] = facts.generation;
            }
            require(shell.assets.length === facts.beforeSourceCount, "candidate was inserted before acceptance");
            generationDialog.auditionPreview();
            stage = 8;
            break;
        case 8:
            require(!generationDialog.playbackError, generationDialog.playbackError);
            if (!generationDialog.reviewed)
                return;
            facts.reviewed = true;
            generationDialog.keepPreview();
            stage = 9;
            break;
        case 9:
            if (generationDialog.controller.accepting)
                return;
            require(!generationDialog.controller.errorText, generationDialog.controller.errorText);
            require(shell.assets.length === facts.beforeSourceCount + 1, "accepted material not owned by project");
            facts.source = shell.assets[shell.assets.length - 1].sourceDisclosure;
            if (generationSwitchCase && !facts.cloud) {
                facts.beforeSourceCount = shell.assets.length;
                stage = 12;
                return;
            }
            require(shell.flushDrafts(), "project checkpoint failed");
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 4;
            break;
        case 10:
            if (waveAssistant.busy)
                return;
            const nextCatalog = waveAssistant.models.agy;
            require(nextCatalog && nextCatalog.models.length, waveAssistant.modelErrors.agy || "Gemini model catalog empty");
            const nextModel = nextCatalog.models.find(m => m.isDefault) || nextCatalog.models[0];
            const nextEffort = nextModel.defaultReasoningEffort || "";
            waveAssistant.selectModel("agy", nextModel.model, nextEffort);
            require(waveAssistant.settings.provider === "agy" && waveAssistant.settings.codex.model === facts.model && waveAssistant.settings.codex.effort === facts.effort, "switch lost previous model configuration");
            startingSnapshot = JSON.stringify(editor.adjustment.snapshot());
            waveAssistant.send("Continue the same conversation. Inspect the current draft and stage only one edit, changing source gain to -450 centibels. Keep the previous 100 ms fade-out. Use the registered Wave editing tools.", shell.assistantContext("project", false));
            stage = 11;
            break;
        case 11:
            if (waveAssistant.busy)
                return;
            const turns = waveAssistant.exchanges;
            require(turns.length === 2 && turns[0].id === facts.firstEntry.id, "switch lost the previous turn");
            const next = turns[1];
            require(next.status === "completed" && next.turn_id && next.provider === "agy", next.error || "second provider turn did not complete");
            require(next.conversation_id === turns[0].conversation_id && next.proposal && next.proposal.edits.length === 1, "switch did not preserve a reviewable conversation");
            require(JSON.stringify(editor.adjustment.snapshot()) === startingSnapshot, "second provider changed native editor before acceptance");
            require(shell.applyAssistantProposal(next.id, next.proposal), "second provider proposal rejected");
            require(editor.adjustment.gainCentibels === -450 && editor.adjustment.fadeOutMillis === 100, "second provider edit mismatch");
            editor.undo();
            require(JSON.stringify(editor.adjustment.snapshot()) === startingSnapshot, "second provider undo lost prior native edits");
            editor.redo();
            require(editor.adjustment.gainCentibels === -450 && editor.adjustment.fadeOutMillis === 100, "second provider redo mismatch");
            facts.switched = true;
            facts.entries = waveAssistant.exchanges;
            require(shell.flushDrafts(), "second provider checkpoint failed");
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 4;
            break;
        case 12:
            if (generationDialog.visible || generationDialog.controller.candidates.length)
                return;
            generationMenu.presentProposal(generationAction, generationText, 2);
            generationDialog.selectSubscription(true);
            require(generationDialog.subscriptionSelected, "model picker did not select OpenAI");
            stage = 13;
            break;
        case 13:
            if (narrationCase) {
                if (generationDialog.controller.loadingSubscriptionVoices)
                    return;
                const voices = generationDialog.voiceProfiles;
                require(voices.length > 0, "OpenAI voice catalog did not load");
                const profile = voices.find(voice => voice.description.includes("Former wire walker")) || voices[0];
                generationDialog.chooseSubscriptionVoice(profile.voice_id);
                require(generationDialog.selectedVoiceId === profile.voice_id, "public OpenAI voice not selected");
                facts.publicVoices = voices.length;
            }
            stage = 6;
            break;
        case 60:
            require(!timelineReview.notice && !materialPlayer.errorText, timelineReview.notice || materialPlayer.errorText);
            if (!timelineReview.heardOriginal || timelineReview.preparingMix)
                return;
            require(materialPlayer.assemblyTrackPeaks.length === 4, "the four-track mix was not audible");
            timelineReview.audition("edit", "");
            require(timelineReview.auditionStartMillis > 0 && materialPlayer.active,
                "changing takes should play the same position");
            stage = 61;
            break;
        case 61: {
            require(!timelineReview.notice && !materialPlayer.errorText, timelineReview.notice || materialPlayer.errorText);
            if (!timelineReview.heardEdit || timelineReview.preparingMix)
                return;
            if (++batchClipIndex < 3) {
                require(timelineReview.focusClip(batchClipIndex) && !timelineReview.heardOriginal && !timelineReview.heardEdit,
                    "the next clip inherited audition state");
                timelineReview.audition("original", "");
                stage = 60;
                return;
            }
            require(timelineReview.clipRows.every(row => row.heardOriginal && row.heardEdit), "a clip audition was lost");
            timelineReview.updateClipRow(1, {included: false});
            require(timelineReview.auditioned && timelineReview.includedClips.length === 2,
                "the decline choice did not change the selected clips");
            const expected = timelineReview.includedClips.map(row => row.gain.clip_id);
            timelineReview.adopt();
            require(!timelineReview.visible && assembly.undoStack.length === reviewUndoBase + 1,
                "clip gains did not produce one undo entry");
            require(assembly.tracks.every(track => track.clips[0].gainCentibels
                === ({"Dialogue A": -600, "Dialogue C": -900}[track.name] || 0)),
                "the wrong clip gains were adopted");
            const adopted = assembly.authoredJson(assembly.document);
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === startingSnapshot, "one undo did not restore the full mix");
            assembly.redo();
            require(assembly.authoredJson(assembly.document) === adopted && shell.flushDrafts(), "redo lost the approved batch");
            const receipt = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
            require(receipt.resolution === "applied" && receipt.applied_clip_ids.length === 2
                && expected.every(clipId => receipt.applied_clip_ids.includes(clipId)), "the receipt lists the wrong clips");
            facts.auditionedClips = 3;
            facts.singleUndoRedo = true;
            facts.appliedClipIds = receipt.applied_clip_ids;
            exportDialogueTestMix("clip-gains-before.wav", unprocessedMix, false);
            stage = 62;
            break;
        }
        case 62:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            exportDialogueTestMix("clip-gains-adopted.wav", assembly.document, false);
            stage = 63;
            break;
        case 63:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 64;
            break;
        case 64:
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        case 65:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        case 70:
            if (timelineReview.running)
                return;
            require(timelineReview.ready && timelineReview.listeningToMix && !timelineReview.auditioned,
                timelineReview.notice || "replacement mix was not prepared");
            require(timelineReview.mixStartMillis === replacementStart - 500
                && timelineReview.mixEndMillis === replacementEnd + 500, "the replacement seam context is wrong");
            timelineReview.adopt();
            require(timelineReview.visible && assembly.authoredJson(assembly.document) === startingSnapshot,
                "an unreviewed replacement was adopted");
            exportDialogueTestMix("sound-proposed.wav", timelineReview.details.proposed_mix, false);
            stage = 71;
            break;
        case 71:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            materialPlayer.armFirstDeviceReadTiming();
            timelineReview.audition("original", "");
            stage = 72;
            break;
        case 72:
            require(!timelineReview.notice && !materialPlayer.errorText, timelineReview.notice || materialPlayer.errorText);
            if (timelineReview.preparingMix || !timelineReview.heardOriginal)
                return;
            require(materialPlayer.firstDeviceReadWallMillis() > 0 && materialPlayer.position > 500,
                "original mix did not play into the replacement range");
            materialPlayer.seek(timelineReview.editEndInAudition + 100);
            stage = 81;
            break;
        case 81:
            if (materialPlayer.position < timelineReview.editEndInAudition)
                return;
            require(materialPlayer.active && materialPlayer.position >= timelineReview.editEndInAudition
                && materialPlayer.position < timelineReview.auditionDurationMillis,
                "the original mix is not playing in the trailing context");
            materialPlayer.armFirstDeviceReadTiming();
            timelineReview.audition("edit", "");
            require(timelineReview.auditionStartMillis === 0 && !timelineReview.auditioned,
                "a late A/B switch skipped the unheard replacement");
            facts.lateSwitchReplaysEdit = true;
            stage = 73;
            break;
        case 73:
            require(!timelineReview.notice && !materialPlayer.errorText, timelineReview.notice || materialPlayer.errorText);
            if (timelineReview.preparingMix || !timelineReview.auditioned)
                return;
            require(materialPlayer.firstDeviceReadWallMillis() > 0, "replacement mix did not read from the audio device");
            timelineReview.audition("original", "");
            require(timelineReview.auditionStartMillis > timelineReview.editStartInAudition
                && timelineReview.auditionStartMillis < timelineReview.editEndInAudition,
                "an in-range A/B switch lost the playback position");
            facts.comparisonPositionMillis = timelineReview.auditionStartMillis;
            stage = 80;
            break;
        case 80:
            require(!timelineReview.notice && !materialPlayer.errorText, timelineReview.notice || materialPlayer.errorText);
            if (timelineReview.preparingMix || materialPlayer.firstDeviceReadWallMillis() <= 0)
                return;
            timelineReview.adopt();
            stage = 74;
            break;
        case 74: {
            if (timelineReview.accepting)
                return;
            require(!timelineReview.visible && shell.assets.length === 3
                && assembly.undoStack.length === reviewUndoBase + 1, timelineReview.notice || "replacement adoption failed");
            const editedTrack = assembly.tracks[dialogueTrackIndex];
            const clip = editedTrack.clips.find(item => item.timelineStartMillis === replacementStart);
            require(clip && clip.sourceEndMillis - clip.sourceStartMillis === replacementEnd - replacementStart
                && clip.fadeInMillis === 15 && clip.fadeOutMillis === 15, "adopted clip has the wrong range or joins");
            if (importedReplacementCase) {
                const receipt = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                const materialId = receipt.proposal.timeline_plan.operations[0].material_id;
                require(clip.assetId === materialId && shell.assets.some(asset => asset.id === materialId),
                    "adoption used material other than the reviewed source");
            }
            const otherTrack = 1 - dialogueTrackIndex;
            require(JSON.stringify(assembly.tracks[otherTrack]) === JSON.stringify(unprocessedMix.tracks[otherTrack]),
                "the replacement altered another track");
            const adopted = assembly.authoredJson(assembly.document);
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === startingSnapshot, "one undo did not restore the original mix");
            assembly.redo();
            require(assembly.authoredJson(assembly.document) === adopted && shell.flushDrafts(), "redo lost the replacement");
            facts.singleUndoRedo = true;
            facts.joinMillis = 15;
            exportDialogueTestMix("sound-original.wav", unprocessedMix, false);
            stage = 75;
            break;
        }
        case 75:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            exportDialogueTestMix("sound-other-original.wav", unprocessedMix, true);
            stage = 76;
            break;
        case 76:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            exportDialogueTestMix("sound-other-adopted.wav", assembly.document, true);
            stage = 77;
            break;
        case 77:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            independentEditor.saveProject("file://" + fixtureRoot + "/assistant.wave");
            stage = 79;
            break;
        case 78:
            if (soundAssemblyController.running)
                return;
            require(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        case 79:
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        }
    }
    Connections {
        target: smoke.timelineReviewCase ? materialPlayer : null
        function onPositionChanged() {
            // A 20 ms audition can finish and release the transport between test timer ticks.
            if ((smoke.stage === 18 || smoke.stage === 16) && materialPlayer.position === 20
                && materialPlayer.firstDeviceReadWallMillis() > 0)
                smoke.shortAuditionPeaks = materialPlayer.assemblyTrackPeaks;
        }
    }
    Timer {
        interval: 200
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                if (++smoke.ticks > 1900)
                    throw new Error("assistant check timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({
                    ok: false,
                    stage: smoke.stage,
                    error: String(error),
                    facts: smoke.facts
                });
            }
        }
    }
}
