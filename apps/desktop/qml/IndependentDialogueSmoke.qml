//! Packaged blind dialogue rehearsal using isolated synthetic media.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property var review
    required property string fixtureRoot
    required property string phase
    required property var fixture
    readonly property bool continuous: !!fixture && fixture.length > 0 && fixture[0].duration === 480000
    property int stage: 0
    property string reportJson: ""
    property var facts: ({})
    property var targets: []
    property var untouched: []
    property var before: null
    property int undoCount: 0
    property int auditionIndex: 0
    property int probeIndex: 0
    property var probes: []
    property int ticks: 0
    property string previousExchange: ""
    property int batchIndex: 0
    property var batchMarks: []
    property real batchPlaybackStart: 0
    property real preparationStarted: 0
    onStageChanged: if (fixtureRoot.length) console.info("Dialogue rehearsal stage " + stage)

    function require(condition, message) {
        if (!condition)
            throw new Error(message);
    }
    function output(name) { return "file://" + fixtureRoot + "/" + name; }
    function finish() { reportJson = JSON.stringify({ok: true, facts: facts}); }
    function at(items, track) {
        const clips = items.filter(value => value.track === track.name);
        return track.clips.map(clip => ({clip: clip, test: clips.find(test => test.timeline === clip.timelineStartMillis)}))
            .filter(value => value.test);
    }
    function render(name, document, soloOther, bounds) {
        const snapshot = assembly.copyAssembly(document);
        if (soloOther)
            snapshot.tracks.forEach(track => track.solo = untouched.includes(track.id));
        soundAssemblyController.exportOptions = {format: "flac24", sampleRate: 48000, channels: 2};
        soundAssemblyController.exportAssembly(snapshot, output(name), bounds.start_ms, bounds.end_ms);
    }
    function assertRender() {
        require(soundAssemblyController.hasResult, soundAssemblyController.errorText || "mix export failed");
    }
    function findDialogue() {
        const selected = [];
        untouched = [];
        assembly.tracks.forEach(track => {
            const found = at(fixture, track);
            if (!found.length)
                untouched.push(track.id);
            for (const item of found) {
                const takes = continuous ? fixture : [item.test];
                if (continuous) require(item.clip.sourceEndMillis - item.clip.sourceStartMillis === 480000,
                    "the eight-minute take is not a continuous clip");
                for (const test of takes) selected.push(Object.assign({}, test, {id: item.clip.id}));
            }
        });
        require(selected.length === fixture.length, "fixture edits lost their original timeline positions");
        targets = selected;
    }
    function matchingCase(clipId, start, end) {
        return targets.find(test => test.id === clipId && test.kind !== "clean"
            && Math.abs(test.timeline + test.start - start) <= 1000
            && Math.abs(test.timeline + test.end - end) <= 1000);
    }
    function inspectProposal(entry) {
        require(entry.proposal && entry.proposal.edits.length, entry.reply || "model supplied no edits");
        const issues = targets.filter(target => target.kind !== "clean");
        const suggested = [];
        for (const edit of entry.proposal.edits) {
            require(edit.operation === "dialogue_repair", "model proposed an edit outside the dialogue scope");
            const plan = edit.plan;
            require(!targets.some(test => test.kind === "clean" && test.id === edit.clip_id
                && (!continuous || (plan.start_ms < test.timeline + test.end && test.timeline + test.start < plan.end_ms))),
                "model proposed a repair to a clean control: " + JSON.stringify(plan));
            const expected = matchingCase(edit.clip_id, plan.start_ms, plan.end_ms);
            require(expected, "model did not localize the repair within one second of the fixture: " + JSON.stringify(plan));
            require(!suggested.includes(expected) && plan.operations.length === 1
                && plan.operations[0].operation === expected.kind, "model chose an incorrect or duplicate repair");
            if (expected.kind === "gain")
                require(Math.abs(plan.operations[0].delta_centibels + expected.delta) <= 350,
                    "model gain would over- or under-correct the level step");
            suggested.push(expected);
        }
        require(suggested.length === issues.length, "model missed a seeded repair");
        facts.proposed = suggested.length;
        facts.cleanControls = targets.length - issues.length;
    }
    function prepareReview(entry) {
        facts.entry = entry;
        require(entry && entry.status === "completed" && entry.turn_id, entry ? entry.error : shell.notice);
        facts.model = entry.model;
        facts.provider = entry.provider;
        facts.effort = entry.effort;
        inspectProposal(entry);
        undoCount = assembly.undoStack.length;
        preparationStarted = Date.now();
        require(shell.applyAssistantProposal(entry.id, entry.proposal), "the chat review did not open");
        stage = 7;
    }
    function selectedProbes(edits) {
        return edits.slice().sort((a, b) => a.plan.start_ms - b.plan.start_ms)
            .map(edit => ({start_ms: Math.max(0, edit.plan.start_ms - 1000),
                end_ms: Math.min(assembly.durationMillis, edit.plan.end_ms + 1000)}));
    }
    function acceptedRanges(entry) {
        return (entry.applied_dialogue_ranges || []).slice().sort((a, b) => a.start_ms - b.start_ms);
    }
    function attachContinuous(document) {
        const test = fixture[0];
        const track = document.tracks.find(strip => strip.name === test.track);
        const asset = shell.assets.find(source => String(source.path).endsWith("/" + test.file));
        const finish = test.timeline + test.duration;
        require(track && asset, "continuous dialogue asset is unavailable");
        const inside = track.clips.filter(clip => clip.timelineStartMillis >= test.timeline && clip.timelineStartMillis < finish);
        require(inside.length === 8 && inside[0].timelineStartMillis === test.timeline, "unexpected guest clip geometry");
        const start = Object.assign({}, inside[0], {assetId: asset.id, adjustmentRevisionId: 0,
            sourceStartMillis: 0, sourceEndMillis: test.duration, fadeOutMillis: inside[inside.length - 1].fadeOutMillis});
        const tail = track.clips.find(clip => clip.timelineStartMillis > finish && clip.sourceEndMillis - clip.sourceStartMillis === 30000);
        require(tail, "could not preserve the clip count on the guest track");
        const parts = inside.map((_, index) => {
            const left = index * 3750;
            return Object.assign({}, tail, {id: index ? backend.newAssemblyObjectId() : tail.id,
                sourceStartMillis: tail.sourceStartMillis + left, sourceEndMillis: tail.sourceStartMillis + left + 3750,
                timelineStartMillis: tail.timelineStartMillis + left, fadeInMillis: index ? 0 : tail.fadeInMillis,
                fadeOutMillis: index === 7 ? tail.fadeOutMillis : 0});
        });
        const clips = [];
        for (const clip of track.clips) {
            if (clip.id === start.id)
                clips.push(start);
            else if (clip.id === tail.id)
                clips.push(...parts);
            else if (!inside.some(original => original.id === clip.id))
                clips.push(clip);
        }
        track.clips = clips;
    }
    function renderProbe(kind, document, other) {
        render(kind + "-" + probeIndex + ".flac", document, other, probes[probeIndex]);
    }
    function step() {
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy || !assembly.hasDocument)
                return;
            shell.showMultitrack();
            facts.tracks = assembly.tracks.length;
            facts.clips = assembly.totalClipCount();
            facts.durationMillis = assembly.durationMillis;
            require(facts.tracks === 12 && facts.durationMillis === 2700000, "long interview fixture did not open");
            if (phase === "dialogue-reopen") {
                const entry = waveAssistant.exchanges.filter(e => e.resolution === "applied" && e.proposal
                    && e.proposal.edits.some(edit => edit.operation === "dialogue_repair")).pop();
                require(entry && acceptedRanges(entry).length === 3, "selective repair receipt did not reopen");
                facts.applied = entry.applied_clip_ids;
                facts.appliedRanges = acceptedRanges(entry);
                require(!shell.applyAssistantProposal(entry.id, entry.proposal), "a saved proposal reopened as actionable");
                facts.repeatBlocked = true;
                probes = selectedProbes(entry.proposal.edits.filter(edit => facts.appliedRanges.some(range =>
                    range.clip_id === edit.clip_id && range.start_ms === edit.plan.start_ms && range.end_ms === edit.plan.end_ms)));
                renderProbe("reopened", assembly.document, false);
                stage = 14;
                return;
            }
            require(facts.clips === 344, "the original 344-clip interview is required");
            if (phase === "dialogue-fixture") {
                independentEditor.importAudio(Array.from(new Set(fixture.map(test => output("inputs/" + test.file)))));
                stage = 1;
                return;
            }
            findDialogue();
            assembly.clearTimeSelection();
            assembly.selectedClipIds = Array.from(new Set(targets.map(test => test.id)));
            assembly.selectedClipId = targets[0].id;
            if (continuous) {
                require(assembly.selectedClipIds.length === 1, "continuous fixture selected more than one clip");
                facts.continuousMillis = 480000;
            }
            require(shell.flushDrafts(), "could not checkpoint the analysis target");
            before = assembly.copyAssembly(assembly.document);
            shell.assistantVisible = true;
            if (phase === "dialogue-resume-review") {
                prepareReview(waveAssistant.exchanges.filter(e => !e.resolution
                    && e.proposal && e.proposal.edits.some(edit => edit.operation === "dialogue_repair")).pop());
                return;
            }
            waveAssistant.loadModels(waveAssistantValidation);
            stage = 3;
            break;
        case 1:
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            shell.refreshSources();
            assembly.mutate(document => {
                if (continuous) { attachContinuous(document); return; }
                let attached = 0;
                for (const track of document.tracks) {
                    for (const item of at(fixture, track)) {
                        const asset = shell.assets.find(source => String(source.path).endsWith("/" + item.test.file));
                        require(asset && item.clip.sourceEndMillis - item.clip.sourceStartMillis === 30000,
                            "could not locate the neutral synthetic take");
                        item.clip.assetId = asset.id;
                        item.clip.adjustmentRevisionId = 0;
                        item.clip.sourceStartMillis = 0;
                        item.clip.sourceEndMillis = 30000;
                        ++attached;
                    }
                }
                require(attached === fixture.length, "some synthetic takes were not attached");
            });
            require(shell.flushDrafts() && assembly.totalClipCount() === 344, "fixture changed the arrangement geometry");
            independentEditor.saveProject(output("Blind interview.wave"));
            stage = 2;
            break;
        case 2:
            if (!independentEditor.busy) {
                require(!independentEditor.errorText, independentEditor.errorText);
                finish();
            }
            break;
        case 3: {
            if (waveAssistant.busy)
                return;
            const provider = waveAssistantValidation;
            const catalog = waveAssistant.models[provider];
            const models = catalog && catalog.models || [];
            const row = waveAssistantTestModel ? models.find(model => model.model === waveAssistantTestModel)
                : models.find(model => model.isDefault) || models[0];
            require(row && row.model !== "wave-local-fixture", waveAssistant.modelErrors[provider] || "real model unavailable");
            const effort = waveAssistantTestEffort || row.defaultReasoningEffort || "";
            waveAssistant.selectModel(provider, row.model, effort);
            facts.model = row.model;
            facts.provider = provider;
            facts.effort = effort;
            const exchanges = waveAssistant.exchanges;
            previousExchange = exchanges.length ? exchanges[exchanges.length - 1].id : "";
            shell.notice = "";
            require(shell.sendDialogueMessage("请根据 Wave 的本地测量检查所选访谈对白。判断哪些片段有突发电平变化或局部持续底噪，正常停顿和干净对白应保留。用 wave_stage_dialogue_repair 提出有依据的局部增益或降噪，使用工程时间和真实片段 ID，避免整段套用。简述每项依据。"),
                "could not send the native dialogue request");
            stage = 4;
            break;
        }
        case 4: {
            if (waveAssistant.busy || dialogueAnalysis.running || shell.pendingDialogueRequest)
                return;
            const entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
            if (!entry || entry.id === previousExchange) {
                require(!shell.notice && !waveAssistant.error, shell.notice || waveAssistant.error);
                return;
            }
            prepareReview(entry);
            break;
        }
        case 7:
            if (review.running)
                return;
            facts.preparationMillis = Date.now() - preparationStarted;
            facts.candidateErrors = review.clipRows.filter(row => row.error).map(row => ({start_ms: row.start, error: row.error}));
            facts.candidatePreparation = review.clipRows.map(row => ({start_ms: row.start, millis: row.preview.preparation_ms}));
            require(review.ready && review.listeningToMix && review.clipRows.length === facts.proposed
                && review.clipRows.every(row => !row.error), review.notice || "some repair candidates could not be prepared: " + review.status);
            review.adopt();
            require(review.visible && assembly.undoStack.length === undoCount,
                "an unheard batch could be applied");
            review.audition("original", "");
            stage = 8;
            break;
        case 8:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!review.heardOriginal || review.preparingMix)
                return;
            require(materialPlayer.assemblyTrackPeaks.length === 12, "A/B did not play the full twelve-track mix");
            review.audition("edit", "");
            require(review.auditionStartMillis > 0, "A/B did not preserve the playback position");
            stage = 9;
            break;
        case 9:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!review.heardEdit || review.preparingMix)
                return;
            if (++auditionIndex < review.clipRows.length) {
                require(review.focusClip(auditionIndex), "could not focus the next repair");
                review.audition("original", "");
                stage = 8;
                return;
            }
            facts.auditioned = auditionIndex;
            require(review.clipRows.every(row => row.heardOriginal && row.heardEdit), "A/B did not reach a repair interval");
            for (let index = 0; index < review.clipRows.length; ++index) {
                const row = review.clipRows[index];
                const target = matchingCase(row.preview.clip_id, row.start, row.end);
                if (target.decline)
                    review.setIncluded(index, false);
            }
            require(review.includedClips.length === 3, "the batch must include three repairs and decline one");
            facts.acceptedPlans = review.includedClips.map(row => facts.entry.proposal.edits.find(edit =>
                edit.clip_id === row.preview.clip_id && edit.plan.start_ms === row.start && edit.plan.end_ms === row.end));
            probes = selectedProbes(facts.acceptedPlans);
            require(review.previewIncludedDialogue(), review.notice || "the checked subset could not be auditioned together");
            batchIndex = 0;
            review.audition("original", "");
            batchPlaybackStart = review.auditionStartMillis;
            stage = 16;
            break;
        case 16:
        case 17: {
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            const row = review.includedClips[batchIndex];
            const time = review.mixStartMillis + materialPlayer.position;
            if (!materialPlayer.playing || review.preparingMix || time < row.start + 200 || time >= row.end
                || materialPlayer.position < batchPlaybackStart + 120 || !materialPlayer.firstDeviceReadWallMillis()
                || !materialPlayer.assemblyTrackPeaks.length) return;
            require(materialPlayer.assemblyTrackPeaks.length === 12, "batch audition omitted tracks");
            batchMarks.push({role: review.playingRole, start_ms: row.start, reached_ms: time});
            if (stage === 16) {
                if (batchIndex + 1 < review.includedClips.length) {
                    review.jumpToBatchRepair(++batchIndex);
                    batchPlaybackStart = review.batchCueMillis;
                } else {
                    review.audition("edit", "");
                    require(review.auditionStartMillis > row.start - review.mixStartMillis, "batch A/B lost the current position");
                    batchPlaybackStart = review.auditionStartMillis;
                    stage = 17;
                }
            } else if (batchIndex > 0) {
                review.jumpToBatchRepair(--batchIndex);
                batchPlaybackStart = review.batchCueMillis;
            } else {
                facts.batchAuditioned = batchMarks;
                review.stopAudition();
                renderProbe("preview", review.mixReview.proposed_mix, false);
                stage = 18;
            }
            break;
        }
        case 18:
            if (soundAssemblyController.running) return;
            assertRender();
            if (++probeIndex < probes.length) { renderProbe("preview", review.mixReview.proposed_mix, false); return; }
            probeIndex = 0;
            review.adopt();
            require(review.accepting, review.notice || "review did not start atomic adoption");
            review.adopt();
            stage = 10;
            break;
        case 10: {
            if (review.accepting)
                return;
            require(!review.visible && assembly.undoStack.length === undoCount + 1,
                review.notice || "adoption should create one Undo entry");
            const edited = assembly.copyAssembly(assembly.document);
            require(assembly.tracks.filter(track => untouched.includes(track.id)).every(track =>
                JSON.stringify(track) === JSON.stringify(before.tracks.find(original => original.id === track.id))),
                "another track's authored state changed");
            assembly.undo();
            require(assembly.authoredJson(before) === assembly.authoredJson(assembly.document),
                "one Undo did not restore the original arrangement");
            assembly.redo();
            require(assembly.authoredJson(edited) === assembly.authoredJson(assembly.document)
                && shell.flushDrafts(), "Redo did not restore exactly the chosen edits");
            facts.singleUndoRedo = true;
            const accepted = waveAssistant.exchanges.find(entry => entry.id === facts.entry.id);
            require(accepted && accepted.resolution === "applied" && acceptedRanges(accepted).length === 3,
                "conversation did not retain the selected repairs");
            facts.applied = accepted.applied_clip_ids;
            facts.appliedRanges = acceptedRanges(accepted);
            require(!shell.applyAssistantProposal(accepted.id, accepted.proposal) && assembly.undoStack.length === undoCount + 1,
                "an applied repair could be staged again");
            facts.repeatBlocked = true;
            facts.probes = probes;
            independentEditor.saveProject(output("Reviewed interview.wave"));
            stage = 11;
            break;
        }
        case 11:
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            renderProbe("adopted", assembly.document, false);
            stage = 12;
            break;
        case 12:
            if (soundAssemblyController.running)
                return;
            assertRender();
            renderProbe("other-before", before, true);
            stage = 13;
            break;
        case 13:
            if (soundAssemblyController.running)
                return;
            assertRender();
            renderProbe("other-after", assembly.document, true);
            stage = 15;
            break;
        case 14:
            if (soundAssemblyController.running)
                return;
            assertRender();
            if (++probeIndex < probes.length)
                renderProbe("reopened", assembly.document, false);
            else
                finish();
            break;
        case 15:
            if (soundAssemblyController.running)
                return;
            assertRender();
            if (++probeIndex < probes.length) {
                renderProbe("adopted", assembly.document, false);
                stage = 12;
            } else {
                finish();
            }
            break;
        }
    }

    Timer {
        interval: 120
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                smoke.require(++smoke.ticks < 5800, "dialogue rehearsal timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
