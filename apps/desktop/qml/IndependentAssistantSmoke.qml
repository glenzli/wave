//! Opt-in packaged editor check. Uses the actual provider catalog and turn.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var editor
    required property var assembly
    required property var generationMenu
    required property string testCase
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
    function require(value, message) {
        if (!value)
            throw new Error(message);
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
            if (reopening) {
                if (generationSwitchCase) {
                    require(shell.assets.length === 2, "both adopted sources must reopen in the portable project");
                    facts.sourceCount = shell.assets.length;
                } else if (generationCase) {
                    require(shell.assets.length >= 1, "accepted material not in portable project");
                    const entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
                    require(entry && entry.resolution === "applied" && entry.proposal.action === generationAction, "generation proposal receipt not restored");
                    facts.entry = entry;
                    facts.sourceCount = shell.assets.length;
                } else if (testCase === "restoration") {
                    require(editor.adjustment.deHumEnabled && editor.adjustment.compressorEnabled && editor.adjustment.editSegments.some(s => s.gainCentibels === -600), "restoration edits not restored");
                    facts.adjustment = editor.adjustment.snapshot();
                } else if (testCase === "multitrack") {
                    shell.showMultitrack();
                    require(assembly.tracks[0].gainCentibels === -450 && assembly.tracks[0].clips[0].panPercent === -25, "AI track and clip edits lost");
                    facts.track = assembly.tracks[0];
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
            if (testCase === "multitrack")
                shell.showMultitrack();
            require(shell.flushDrafts(), "draft checkpoint failed");
            startingSnapshot = testCase === "multitrack" ? assembly.authoredJson(assembly.document) : editor.hasAsset ? JSON.stringify(editor.adjustment.snapshot()) : "empty";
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
            const context = shell.assistantContext("project", false);
            require(context && context.mode === (testCase === "multitrack" ? "multitrack" : editor.hasAsset ? "waveform" : "empty"), "native context unavailable");
            facts.model = row.model;
            facts.effort = effort;
            facts.provider = provider;
            let prompt = "Inspect this current Wave project and stage exactly two edits: change the source gain to minus 3 dB (value -300 centibels) and set fades to 0 ms fade-in and 100 ms fade-out. Use the registered Wave editing tools. Do not change anything else. Respond briefly.";
            if (testCase === "multitrack")
                prompt = "Inspect the multitrack project, set the first track gain to -450 centibels and its first clip pan to -25. Stage exactly these two operations. Do not change anything else.";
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
            if (generationCase) {
                require(entry.proposal && entry.proposal.action === generationAction && entry.proposal.action_text, "native generation action not staged");
                require(!generationDialog.visible && !generationDialog.controller.running && !generationDialog.controller.candidates.length, "provider started generation before review");
                facts.beforeSourceCount = shell.assets.length;
                require(shell.applyAssistantProposal(entry.id, entry.proposal), "generation proposal not accepted");
                require(generationDialog.visible, "native candidate dialog not opened");
                stage = 6;
                return;
            }
            if (testCase === "multitrack") {
                require(entry.proposal && entry.proposal.edits.length === 2, "two track and clip proposals missing");
                require(assembly.authoredJson(assembly.document) === startingSnapshot, "provider mutated assembly");
                const prior = assembly.undoStack.length;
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
            if (provider === "clipboard" || generationCase || testCase === "multitrack") {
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
