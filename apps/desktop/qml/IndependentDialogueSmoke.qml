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
    readonly property string tailEffect: fixture && fixture.length ? fixture[0].tail_effect || "" : ""
    readonly property bool impactReuse: !!(tailEffect && fixture[0].impact_reuse)
    readonly property string savedReviewMode: fixture && fixture.length ? fixture[0].saved_review_mode || "" : ""
    readonly property string editReviewCase: fixture && fixture.length ? fixture[0].edit_review_case || "" : ""
    readonly property int expectedAdoptions: tailEffect ? fixture[0].expected_adoptions || 1 : 3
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
    property real switchRequested: 0
    property real batchSeekTarget: 0
    property real impactMeasureStarted: 0
    property string backgroundTarget: ""
    property var backgroundSwitches: []
    property int repairCheckboxIndex: 0
    property var rowContinuity: []
    property int projectSaveCount: 0
    property int projectSaveCountBeforeReview: 0
    onStageChanged: if (fixtureRoot.length) console.info("Dialogue rehearsal stage " + stage)

    IndependentImpactReuseSmoke { id: reuseSmoke; review: smoke.review; workspace: smoke.assembly }
    Connections {
        target: independentEditor
        function onProjectSaved(): void { ++smoke.projectSaveCount; }
    }

    function require(condition, message) {
        if (!condition)
            throw new Error(message);
    }
    function output(name) { return "file://" + fixtureRoot + "/" + name; }
    function finish() { reportJson = JSON.stringify({ok: true, facts: facts}); }
    function control(item, name) {
        if (!item) return null;
        if (item.objectName === name && item.visible) return item;
        for (const child of item.children || []) {
            const found = control(child, name);
            if (found) return found;
        }
        return null;
    }
    function clickReview(name) {
        const button = control(review.contentItem, name);
        require(button && button.enabled, "review control unavailable: " + name);
        button.clicked();
    }
    function compareTo(role) {
        switchRequested = Date.now();
        clickReview("auditionPlan-" + role);
    }
    function readContinuity(minimumSwitches) {
        const continuity = materialPlayer.finishAuditionContinuityCheck();
        require(continuity.switches >= minimumSwitches, "a requested device handoff did not complete");
        require(continuity.missing_frames === 0, "a switch padded the audio buffer");
        require(continuity.max_frame_delta === 0, "a switch moved the device playhead");
        return continuity;
    }
    function readMixImpact(edits, fullProject) {
        const impact = review.mixImpact;
        const label = control(review.contentItem, "mixImpactSummary");
        require(impact && !impact.unavailable && impact.outside_frames > 0 && label && label.text.length > 0,
            "the AI review did not display a measured mix impact");
        const start = fullProject ? 0 : review.mixStartMillis;
        const end = fullProject ? assembly.durationMillis : review.mixEndMillis;
        require(impact.window_start_frame === start * 48 && impact.window_end_frame === end * 48,
            "the mix impact came from another window");
        for (const span of impact.outside) {
            require(span.start_frame < span.end_frame
                && edits.every(edit => span.end_frame <= edit.start_ms * 48 || span.start_frame >= edit.end_ms * 48),
                "a measured outside range overlaps the edit");
            const shownRange = review.range(Math.floor(span.start_frame / 48), Math.ceil(span.end_frame / 48));
            require(label.text.includes(shownRange), "the measured range is missing from the AI review");
        }
        return Object.assign({}, impact, {displayed: label.text});
    }
    function auditionMeasuredTail() {
        clickReview("auditionMixTail");
        require(review.tailCueMillis === Math.floor(facts.fullMixImpact.tail_cue_frame / 48),
            "tail audition did not seek to the reported cue");
        stage = 26;
    }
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
        stage = 6;
    }
    function editAroundPendingReview(entry, overlap) {
        const track = 0;
        const clip = assembly.tracks[track].clips.find(item =>
            item.timelineStartMillis > 1200000 && item.sourceEndMillis - item.sourceStartMillis > 4000);
        require(clip && !entry.proposal.edits.some(edit => edit.clip_id === clip.id),
            "the synthetic manual edit must use a different clip");
        assembly.selectClip(track, clip.id, 0, false);
        const original = assembly.authoredJson(assembly.document);
        const destination = overlap ? entry.proposal.edits[0].plan.start_ms + 100 : clip.timelineStartMillis + 650;
        assembly.moveClip(track, clip.id, destination);
        require(assembly.clipById(clip.id).timelineStartMillis === destination && shell.flushDrafts(),
            "the manual move could not be checkpointed");
        if (!overlap) {
            assembly.seekTo(destination + 2000);
            assembly.zoomBy(1.4);
            assembly.splitSelectedClip();
            require(assembly.totalClipCount() === 345 && shell.flushDrafts(), "the manual split failed");
            const edited = assembly.authoredJson(assembly.document);
            assembly.undo();
            require(assembly.totalClipCount() === 344 && shell.flushDrafts(), "undo did not restore the moved clip");
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === original && shell.flushDrafts(),
                "undo did not restore the original arrangement");
            assembly.redo();
            assembly.redo();
            require(assembly.authoredJson(assembly.document) === edited && shell.flushDrafts(),
                "redo did not restore both manual edits");
        }
        assembly.selectTimeRange(destination + 250, destination + 750);
        facts.manual = { id: clip.id, destination: destination, clips: assembly.totalClipCount(),
            revision: assembly.document.revisionId, range: assembly.timeSelection };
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
    function renderTrackProbe(document) {
        const bounds = probes[probeIndex];
        soundAssemblyController.exportStems(document, output("."), false, bounds.start_ms, bounds.end_ms);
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
                require(entry && acceptedRanges(entry).length === expectedAdoptions, "selective repair receipt did not reopen");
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
            require(facts.clips === (fixture[0]?.expected_clips ?? (editReviewCase === "adopt" ? 345 : 344)),
                "the synthetic interview has the wrong clip count");
            if (phase === "dialogue-tail") {
                const busIndex = assembly.document.buses.findIndex(bus => bus.name === "Dialogue");
                require(busIndex >= 0, "the original dialogue bus is missing");
                const bus = assembly.document.buses[busIndex];
                const insert = tailEffect === "reverb"
                    ? {kind: "reverb", enabled: true, mixPercent: 42, decayMillis: 4200, preDelayMillis: 120}
                    : {kind: "delay", enabled: true, mixPercent: 32, delayMillis: 1200, feedbackPercent: 60};
                assembly.setBusValue(busIndex, "inserts", bus.inserts.concat(insert));
                require(assembly.document.buses[busIndex].inserts.length === bus.inserts.length + 1,
                    "the native insert could not be added");
                facts.effect = insert;
            }
            if (phase === "dialogue-fixture") {
                independentEditor.importAudio(Array.from(new Set(fixture.map(test => output("inputs/" + test.file)))));
                stage = 1;
                return;
            }
            findDialogue();
            if (editReviewCase && phase === "dialogue-resume-review") {
                const entry = waveAssistant.exchanges.find(item => item.id === fixture[0].kept_entry);
                require(entry && !entry.resolution, "the saved chat proposal could not be reopened");
                if (["outside", "overlap", "undo"].includes(editReviewCase))
                    editAroundPendingReview(entry, editReviewCase !== "outside");
                if (editReviewCase === "undo") {
                    assembly.undo();
                    require(shell.flushDrafts() && assembly.document.revisionId > facts.manual.revision,
                        "undo did not checkpoint the repaired scope");
                }
                if (editReviewCase === "target") {
                    const id = entry.proposal.edits[0].clip_id;
                    const location = assembly.clipLocation(id);
                    assembly.selectClip(location.trackIndex, id, 0, false);
                    assembly.setClipValue("gainCentibels", assembly.clipById(id).gainCentibels + 100);
                    require(shell.flushDrafts(), "the changed target was not saved");
                    const start = entry.proposal.edits[0].plan.start_ms;
                    assembly.selectTimeRange(start, start + 150);
                    facts.manual = {id: id, revision: assembly.document.revisionId, range: assembly.timeSelection};
                }
                before = assembly.copyAssembly(assembly.document);
                shell.assistantVisible = true;
                prepareReview(entry);
                return;
            }
            if ((savedReviewMode === "resume" || savedReviewMode === "dismiss") && phase === "dialogue-resume-review") {
                before = assembly.copyAssembly(assembly.document);
                shell.assistantVisible = true;
                const entry = waveAssistant.exchanges.find(e => e.id === fixture[0].kept_entry);
                require(entry && !entry.resolution, "the saved proposal did not reopen unresolved");
                const proposedClips = new Set(entry.proposal.edits.map(edit => edit.clip_id));
                const track = assembly.tracks.findIndex(row => row.clips.some(clip => !proposedClips.has(clip.id)));
                const outside = assembly.tracks[track]?.clips.find(clip => !proposedClips.has(clip.id));
                require(outside, "the saved review fixture needs an unrelated clip");
                assembly.clearTimeSelection();
                assembly.selectClip(track, outside.id, 0, false);
                require(assembly.selectedClipId === outside.id, "the timeline did not move away from the saved review");
                prepareReview(entry);
                return;
            }
            assembly.clearTimeSelection();
            assembly.selectedClipIds = Array.from(new Set(targets.map(test => test.id)));
            assembly.selectedClipId = targets[0].id;
            if (editReviewCase === "seed" || editReviewCase === "impact-seed")
                assembly.selectTimeRange(targets[0].timeline + 30000, targets[0].timeline + 440000);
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
            if (phase === "dialogue-tail") {
                independentEditor.saveProject(output("Blind interview.wave"));
                stage = 31;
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
        case 31:
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            waveAssistant.loadModels(waveAssistantValidation);
            stage = 3;
            break;
        case 3: {
            if (waveAssistant.busy)
                return;
            const provider = waveAssistantValidation;
            const catalog = waveAssistant.models[provider];
            const models = catalog && catalog.models || [];
            const row = waveAssistantTestModel ? models.find(model => model.model === waveAssistantTestModel)
                : models.find(model => model.isDefault) || models[0];
            require(row && (tailEffect || row.model !== "wave-local-fixture"),
                waveAssistant.modelErrors[provider] || "the dialogue proposal provider is unavailable");
            const effort = waveAssistantTestEffort || row.defaultReasoningEffort || "";
            waveAssistant.selectModel(provider, row.model, effort);
            facts.model = row.model;
            facts.provider = provider;
            facts.effort = effort;
            const exchanges = waveAssistant.exchanges;
            previousExchange = exchanges.length ? exchanges[exchanges.length - 1].id : "";
            shell.notice = "";
            const message = tailEffect ? "Wave effect tail fixture. Replay the recorded local dialogue repair suggestions."
                : "请根据 Wave 的本地测量检查所选访谈对白。判断哪些片段有突发电平变化或局部持续底噪，正常停顿和干净对白应保留。用 wave_stage_dialogue_repair 提出有依据的局部增益或降噪，使用工程时间和真实片段 ID，避免整段套用。简述每项依据。";
            require(shell.sendDialogueMessage(message),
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
        case 6: {
            if (savedReviewMode === "dismiss") {
                const dismiss = control(shell.contentItem, "dismissAssistantTurn");
                if (!dismiss || !dismiss.enabled)
                    return;
                require(JSON.parse(waveExternalAudioEdit.savedDialogueReview(facts.entry.id)).state,
                    "the chat dismissal fixture lost its saved candidates");
                dismiss.clicked();
                const entry = waveAssistant.exchanges.find(e => e.id === facts.entry.id);
                require(entry && entry.resolution === "dismissed" && !review.visible
                    && !JSON.parse(waveExternalAudioEdit.savedDialogueReview(entry.id)).state,
                    "dismissing from the chat retained the pending review");
                facts.dismissedReview = true;
                require(shell.saveProject(false), "could not save the dismissed review state");
                stage = 2;
                break;
            }
            const prepare = control(shell.contentItem, "applyAssistantTurn");
            if (!prepare || !prepare.enabled)
                return;
            preparationStarted = Date.now();
            prepare.clicked();
            if (editReviewCase === "overlap" || editReviewCase === "target") {
                const dock = control(shell.contentItem, "waveAssistantSidebar");
                require(!review.visible && dock && dock.notice.length && !review.proposal
                    && assembly.authoredJson(assembly.document) === assembly.authoredJson(before)
                    && JSON.stringify(assembly.timeSelection) === JSON.stringify(facts.manual.range),
                    "an overlapping edit was not rejected without disturbing the live selection");
                facts.rejectNotice = dock.notice;
                finish();
                break;
            }
            require(review.proposal && review.proposal.assistant_id === facts.entry.id,
                editReviewCase === "outside" ? "the unrelated move and split blocked the pending review"
                    : "the native chat button did not open the selected proposal");
            facts.openedFromChat = true;
            if (editReviewCase === "cancel-prep" && !facts.cancelRetried) {
                require(review.running, "the reopened review was not preparing");
                const cancel = control(review.contentItem, "cancelDialoguePreparation");
                facts.canCancelPreparation = !!cancel && cancel.enabled;
                require(facts.canCancelPreparation, "the saved review has no reversible preparation cancel");
                facts.reviewBeforeCancel = waveExternalAudioEdit.savedDialogueReview(facts.entry.id);
                cancel.clicked();
                stage = 85;
                break;
            }
            stage = 7;
            break;
        }
        case 7:
            if (review.running || (savedReviewMode === "resume" && review.measuringFullImpact))
                return;
            facts.preparationMillis = Date.now() - preparationStarted;
            facts.candidateErrors = review.clipRows.filter(row => row.error).map(row => ({start_ms: row.start, error: row.error}));
            facts.candidatePreparation = review.clipRows.map(row => ({start_ms: row.start, millis: row.preview.preparation_ms}));
            require(review.ready && review.listeningToMix && review.clipRows.length === facts.proposed
                && review.clipRows.every(row => !row.error), review.notice || "some repair candidates could not be prepared: " + review.status);
            if (editReviewCase === "seed" || editReviewCase === "impact-seed") {
                for (let index = 0; index < review.clipRows.length; ++index) {
                    if (targets.find(test => test.timeline + test.start === review.clipRows[index].start).decline)
                        review.setIncluded(index, false);
                }
                require(review.includedClips.length === 2 && review.previewIncludedDialogue(),
                    "the seed review did not keep the intended two repairs");
                const jump = control(review.contentItem, "jumpToDialogueRepair");
                require(jump && jump.enabled, "the checked batch has no native cue control");
                jump.activated(2);
                facts.keptCue = review.batchCueMillis;
                require(facts.keptCue > 0, "the seed review did not jump to the second repair");
                facts.keptSelection = assembly.timeSelection;
                facts.keptPreviewRange = assembly.previewSelection;
                if (editReviewCase === "impact-seed") {
                    review.measureFullImpact(null);
                    require(review.measuringFullImpact, "the saved review fixture did not start its full measurement");
                    stage = 81;
                    break;
                }
                projectSaveCountBeforeReview = projectSaveCount;
                require(shell.saveProject(false), "the pending review could not be saved from the project action");
                stage = 63;
                break;
            }
            if (editReviewCase) {
                facts.restoredCue = review.batchCueMillis;
                facts.restoredSelection = assembly.timeSelection;
                facts.restoredPreviewRange = assembly.previewSelection;
                facts.restoredChecked = review.includedClips.map(row => row.start);
                facts.restoredTakes = review.clipRows.filter(row => row.preview.restored_denoise).length;
                require(review.batchAudition && facts.restoredCue === fixture[0].kept_cue,
                    "the saved batch opened at its first repair instead of the last cue");
                const range = fixture[0].kept_selection;
                require(facts.restoredSelection && facts.restoredSelection.start === range.start
                    && facts.restoredSelection.end === range.end
                    && facts.restoredPreviewRange === fixture[0].kept_preview_range
                    && JSON.stringify(facts.restoredChecked) === JSON.stringify(fixture[0].kept_checks),
                    "the saved time selection or checked repairs did not restore");
                require(assembly.authoredJson(assembly.document) === assembly.authoredJson(before),
                    "opening the review overwrote a manual edit");
                require(facts.restoredTakes === 2, "unchanged denoise inputs did not reuse their cached takes");
                if (editReviewCase === "quiet-rekeep") {
                    require(review.measuringFullImpact && !review.mixImpact
                        && waveProposalImpact.startedHandoffImpactScans() === 0,
                        "the saved impact was not still being checked");
                    const check = control(review.contentItem, "includeDialogueRepair-0");
                    require(review.clipRows[0].included, "the first repair is not checked");
                    projectSaveCountBeforeReview = projectSaveCount;
                    require(shell.saveProject(false) && review.status === "keeping",
                        "saving while the old impact is checked did not start");
                    facts.checkboxEnabledWhileSaving = !!check && check.enabled;
                    if (facts.checkboxEnabledWhileSaving)
                        check.click();
                    else if (!check)
                        review.setIncluded(0, false);
                    facts.checkedWhileSaving = review.includedClips.map(row => row.start);
                    stage = 63;
                    break;
                }
                if (editReviewCase === "verified-rekeep" || editReviewCase === "cancel-prep") {
                    stage = 86;
                    break;
                }
                if (editReviewCase === "refresh-impact") {
                    stage = 87;
                    break;
                }
                if (editReviewCase === "changed-batch") {
                    clickReview("auditionPlan-original");
                    stage = 82;
                    break;
                }
                if (editReviewCase === "outside") {
                    projectSaveCountBeforeReview = projectSaveCount;
                    require(shell.saveProject(false), "the reviewed manual revision could not be saved");
                    stage = 63;
                    break;
                }
                if (editReviewCase === "adopt") {
                    clickReview("auditionPlan-original");
                    stage = 80;
                    break;
                }
                finish();
                break;
            }
            if (savedReviewMode === "resume") {
                const checked = review.includedClips.map(row => row.start);
                require(review.batchAudition && JSON.stringify(checked) === JSON.stringify(fixture[0].kept_checks),
                    "the checked batch did not restore");
                require(shell.assistantProposalIsCurrent(facts.entry.id, facts.entry.proposal),
                    "the saved chat action lost the original selection binding");
                require(review.mixImpact && review.mixImpact.restored && waveProposalImpact.startedHandoffImpactScans() === 0,
                    "the saved full mix impact could not be reused without scanning");
                facts.reopenedImpact = {elapsed_ms: Date.now() - preparationStarted, scans: 0,
                    finished_wall_ms: Date.now(), checked: checked, impact: readMixImpact(review.mixImpactEdits, true),
                    restoredDenoise: review.clipRows.filter(row => row.preview.restored_denoise).map(row => row.start)};
                require(facts.reopenedImpact.restoredDenoise.length === 2,
                    "saved denoise audition bytes had to be regenerated");
                require(review.focusClip(0), "could not reopen the first per-repair audition");
                repairCheckboxIndex = review.clipRows.length;
            }
            review.adopt();
            require(review.visible && assembly.undoStack.length === undoCount,
                "an unheard batch could be applied");
            clickReview("auditionPlan-original");
            stage = 8;
            break;
        case 81:
            require(!review.notice, review.notice);
            if (review.measuringFullImpact)
                return;
            require(review.mixImpact && review.mixImpact.project_wide && review.hasTailCue,
                "the fixture could not establish a completed full measurement");
            facts.keptImpact = readMixImpact(review.mixImpactEdits, true);
            projectSaveCountBeforeReview = projectSaveCount;
            require(shell.saveProject(false), "the measured review could not be saved");
            stage = 63;
            break;
        case 82: {
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            const cue = fixture[0].kept_cue;
            if (!materialPlayer.playing || review.preparingMix || materialPlayer.position < cue + 120)
                return;
            compareTo("edit");
            require(review.preparingMix && review.playingRole === "original", "A/B did not enter a pending switch");
            const checkbox = control(review.contentItem, "includeDialogueRepair-2");
            require(!review.clipRows[2].included, "the third repair is already checked");
            if (checkbox && checkbox.enabled)
                checkbox.click();
            else
                review.setIncluded(2, true);
            facts.changedBatch = {before: cue, after: review.batchCueMillis,
                checked: review.includedClips.map(row => row.start), active: materialPlayer.active};
            require(facts.changedBatch.after === cue, "changing a different repair lost the current batch cue");
            require(facts.changedBatch.checked.length === 3 && !materialPlayer.active && !review.preparingMix
                && (!review.mixImpact || !review.mixImpact.project_wide), "an obsolete mix or measurement survived a batch change");
            clickReview("auditionPlan-original");
            stage = 83;
            break;
        }
        case 83: {
            const cue = fixture[0].kept_cue;
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!materialPlayer.playing || review.preparingMix || materialPlayer.position < cue + 120)
                return;
            require(review.activeAuditionStartMillis === cue, "the new batch did not play the preserved cue");
            materialPlayer.armAuditionContinuityCheck();
            compareTo("edit");
            stage = 84;
            break;
        }
        case 84:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.preparingMix || review.playingRole !== "edit")
                return;
            facts.changedBatchDevice = readContinuity(1);
            projectSaveCountBeforeReview = projectSaveCount;
            require(shell.saveProject(false), "the changed batch could not be saved");
            stage = 63;
            break;
        case 85:
            if (review.running || review.visible)
                return;
            require(waveExternalAudioEdit.savedDialogueReview(facts.entry.id) === facts.reviewBeforeCancel
                && waveAssistant.exchanges.find(entry => entry.id === facts.entry.id).resolution === ""
                && !materialPlayer.active && assembly.authoredJson(assembly.document) === assembly.authoredJson(before),
                "canceling a preparation changed the saved review or the project");
            facts.cancelRetried = true;
            stage = 6;
            break;
        case 86:
            if (review.measuringFullImpact)
                return;
            facts.restoredImpactScans = waveProposalImpact.startedHandoffImpactScans();
            require(review.mixImpact && review.mixImpact.restored && waveProposalImpact.startedHandoffImpactScans() === 0
                && review.mixImpact.portable_key === fixture[0].kept_impact_key,
                "the identical saved mix needed another full scan");
            facts.restoredImpact = readMixImpact(review.mixImpactEdits, true);
            finish();
            break;
        case 87:
            require(!review.notice, review.notice);
            if (review.measuringFullImpact)
                return;
            facts.refreshImpactScans = waveProposalImpact.startedHandoffImpactScans();
            require(review.mixImpact && !review.mixImpact.restored && facts.refreshImpactScans === 1
                && review.mixImpact.portable_key !== fixture[0].kept_impact_key,
                "a different renderer did not perform one fresh scan");
            facts.keptImpact = readMixImpact(review.mixImpactEdits, true);
            projectSaveCountBeforeReview = projectSaveCount;
            require(shell.saveProject(false), "the current renderer measurement could not be saved");
            stage = 63;
            break;
        case 80: {
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            const cue = fixture[0].kept_cue;
            if (!materialPlayer.playing || review.preparingMix || materialPlayer.position < cue + 600)
                return;
            require(review.activeAuditionStartMillis === cue && materialPlayer.position < cue + 3000
                && materialPlayer.assemblyTrackPeaks.length === 12,
                "the reopened selection did not audition the saved repair in the full mix");
            facts.playedRestoredCue = {start_ms: cue, reached_ms: materialPlayer.position};
            require(review.focusClip(0), "could not return to the first individual repair");
            repairCheckboxIndex = review.clipRows.length;
            clickReview("auditionPlan-original");
            stage = 8;
            break;
        }
        case 8:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!review.heardOriginal || review.preparingMix)
                return;
            require(materialPlayer.assemblyTrackPeaks.length === 12, "A/B did not play the full twelve-track mix");
            materialPlayer.armAuditionContinuityCheck();
            compareTo("edit");
            require(review.auditionStartMillis > 0, "A/B did not preserve the playback position");
            require(review.playingRole === "original" && materialPlayer.active, "A stopped before B was ready");
            stage = 9;
            break;
        case 9:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!review.heardEdit || review.preparingMix || !review.mixImpact)
                return;
            if (review.mixImpact.project_wide)
                require(savedReviewMode === "resume" && review.mixImpact.measurement_id === facts.reopenedImpact.impact.measurement_id,
                    "the individual audition restored another repair's full mix impact");
            rowContinuity.push({start_ms: review.clipRows[auditionIndex].start,
                switch_ms: materialPlayer.firstDeviceReadWallMillis() - switchRequested,
                mixImpact: readMixImpact(review.mixImpactEdits, review.mixImpact.project_wide)});
            compareTo("original");
            clickReview("auditionPlan-edit");
            require(materialPlayer.active, "rapid cancellation stopped the device stream");
            stage = 19;
            break;
        case 19:
            if (review.preparingMix || review.playingRole !== "edit")
                return;
            compareTo("original");
            stage = 20;
            break;
        case 20:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.preparingMix || review.playingRole !== "original"
                || materialPlayer.position < review.activeAuditionStartMillis + 60)
                return;
            rowContinuity[auditionIndex].device = readContinuity(2);
            if (++auditionIndex < review.clipRows.length) {
                require(review.focusClip(auditionIndex), "could not focus the next repair");
                require(!review.mixImpact, "the previous repair's mix impact remained visible");
                clickReview("auditionPlan-original");
                stage = 8;
                return;
            }
            facts.auditioned = auditionIndex;
            facts.individualAuditions = rowContinuity;
            require(review.clipRows.every(row => row.heardOriginal && row.heardEdit), "A/B did not reach a repair interval");
            facts.repairExclusions = {checkboxes: 0, reviewActions: 0};
            stage = 53;
            break;
        case 53:
            while (repairCheckboxIndex < review.clipRows.length) {
                const index = repairCheckboxIndex;
                const row = review.clipRows[index];
                const target = matchingCase(row.preview.clip_id, row.start, row.end);
                if (target.decline) {
                    require(row.included && !row.error, "repair cannot be unchecked");
                    const checkbox = control(review.contentItem, "includeDialogueRepair-" + index);
                    if (checkbox && checkbox.enabled && checkbox.checked) {
                        checkbox.click();
                        ++facts.repairExclusions.checkboxes;
                    } else {
                        // A virtualized row shares the same action as its checkbox.
                        review.setIncluded(index, false);
                        ++facts.repairExclusions.reviewActions;
                    }
                    require(!review.clipRows[index].included, "repair stayed checked after exclusion");
                    ++repairCheckboxIndex;
                    return;
                }
                ++repairCheckboxIndex;
            }
            require(review.includedClips.length === expectedAdoptions, "the batch did not retain its checked repairs");
            facts.acceptedPlans = review.includedClips.map(row => facts.entry.proposal.edits.find(edit =>
                edit.clip_id === row.preview.clip_id && edit.plan.start_ms === row.start && edit.plan.end_ms === row.end));
            probes = selectedProbes(facts.acceptedPlans);
            clickReview("auditionSelectedDialogue");
            require(review.batchAudition, review.notice || "the checked subset could not be auditioned together");
            if (savedReviewMode === "resume") {
                facts.originalListeningEndMillis = review.mixEndMillis;
                facts.fullMixImpact = readMixImpact(facts.acceptedPlans.map(edit => edit.plan), true);
                require(facts.fullMixImpact.measurement_id === facts.reopenedImpact.impact.measurement_id,
                    "per-repair audition displaced the restored batch result");
                if (fixture[0].remeasure_after_reopen) {
                    const other = review.clipRows.findIndex(row => !row.included);
                    require(other >= 0 && review.focusClip(other) && !review.mixImpact,
                        "a changed repair selection retained the reopened result");
                    review.measureFullImpact(facts.fullMixImpact);
                    require(review.measuringFullImpact, "a changed selection did not start measuring");
                    stage = 62;
                } else {
                    auditionMeasuredTail();
                }
                break;
            }
            require(!review.mixImpact, "the batch retained the previous individual mix impact");
            batchIndex = 0;
            clickReview("auditionPlan-original");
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
                    materialPlayer.armAuditionContinuityCheck();
                    compareTo("edit");
                    require(review.auditionStartMillis > row.start - review.mixStartMillis, "batch A/B lost the current position");
                    batchPlaybackStart = review.auditionStartMillis;
                    stage = 17;
                }
            } else {
                if (!facts.batchContinuity) {
                    facts.batchSwitchMillis = materialPlayer.firstDeviceReadWallMillis() - switchRequested;
                    facts.batchContinuity = readContinuity(1);
                }
                if (batchIndex > 0) {
                    review.jumpToBatchRepair(--batchIndex);
                    batchPlaybackStart = review.batchCueMillis;
                } else {
                    review.jumpToBatchRepair(review.includedClips.length - 1);
                    stage = 21;
                }
            }
            break;
        }
        case 21: {
            if (materialPlayer.position < review.batchCueMillis + 500)
                return;
            if (fixture[0].seek_while_switching) {
                compareTo("original");
                const jump = control(review.contentItem, "jumpToDialogueRepair");
                require(jump && review.preparingMix, "the original mix switch was not pending");
                batchSeekTarget = Math.max(0, review.includedClips[0].start - 500 - review.mixStartMillis);
                const enabled = jump.enabled;
                const cues = [1, review.includedClips.length, 1].map(index => {
                    jump.activated(index);
                    return review.batchCueMillis;
                });
                facts.cuesDuringMixSwitch = {enabled, cues, expected: batchSeekTarget};
                require(enabled && cues[0] === batchSeekTarget && cues[1] > batchSeekTarget
                    && cues[2] === batchSeekTarget, "the A/B switch blocked the selected repair cues");
            } else {
                review.jumpToBatchRepair(0);
                batchSeekTarget = review.batchCueMillis;
                compareTo("original");
            }
            stage = 22;
            break;
        }
        case 22:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!facts.batchSeekSwitch) {
                require(Date.now() - switchRequested < 6000, "a switch waited for the abandoned position after a backward seek");
                if (review.preparingMix || review.playingRole !== "original")
                    return;
                require(review.activeAuditionStartMillis >= batchSeekTarget
                    && review.activeAuditionStartMillis < batchSeekTarget + 1000,
                    "switching immediately after a backward seek used the old cue");
                facts.batchAuditioned = batchMarks;
                facts.batchSeekSwitch = {cue_ms: batchSeekTarget, started_ms: review.activeAuditionStartMillis,
                    switch_ms: materialPlayer.firstDeviceReadWallMillis() - switchRequested};
            }
            if (!review.mixImpact)
                return;
            facts.batchMixImpact = readMixImpact(facts.acceptedPlans.map(edit => edit.plan));
            if (editReviewCase === "adopt") {
                clickReview("adoptTimelinePlan");
                require(review.accepting, review.notice || "the current revision could not adopt the batch");
                stage = 10;
                break;
            }
            if (tailEffect) {
                facts.originalListeningEndMillis = review.mixEndMillis;
                clickReview("measureFullMixImpact");
                require(review.measuringFullImpact && materialPlayer.active,
                    "starting the measurement stopped the audible review");
                impactMeasureStarted = Date.now();
                stage = 48;
                break;
            }
            review.stopAudition();
            renderProbe("preview", review.mixReview.proposed_mix, false);
            stage = 18;
            break;
        case 48: {
            require(!review.notice && review.measuringFullImpact, review.notice || "measurement ended before the cancellation probe");
            if (Date.now() - impactMeasureStarted < 250)
                return;
            const position = materialPlayer.position;
            const role = review.playingRole;
            const cancelledAt = Date.now();
            clickReview("measureFullMixImpact");
            require(!review.measuringFullImpact && !waveProposalImpact.running && materialPlayer.active
                && review.playingRole === role && materialPlayer.position >= position,
                "cancelling the measurement disturbed the audible review");
            facts.measurementIsolation = {cancel_ms: Date.now() - cancelledAt};
            clickReview("measureFullMixImpact");
            const differentRow = review.clipRows.findIndex(row => !row.included);
            require(differentRow >= 0 && review.focusClip(differentRow), "could not change the measured repair");
            require(!review.measuringFullImpact && !waveProposalImpact.running && !review.mixImpact,
                "the previous subset's result survived the focus change");
            clickReview("measureFullMixImpact");
            require(review.measuringFullImpact, "the new focus could not start its own measurement");
            clickReview("auditionSelectedDialogue");
            require(review.batchAudition && !review.measuringFullImpact && !review.mixImpact,
                "the individual repair's result survived the return to the checked batch");
            facts.measurementIsolation.focus_and_subset_reset = true;
            clickReview("auditionPlan-original");
            stage = 50;
            break;
        }
        case 50:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.preparingMix || review.playingRole !== "original"
                || !materialPlayer.firstDeviceReadWallMillis() || materialPlayer.position < 150)
                return;
            require(!review.mixImpact || !review.mixImpact.project_wide, "a stale full result appeared in the new review");
            facts.measurementStartWallMillis = impactMeasureStarted = Date.now();
            clickReview("measureFullMixImpact");
            require(review.measuringFullImpact && materialPlayer.active && review.playingRole === "original",
                "the full measurement did not start behind the same stream");
            stage = 52;
            break;
        case 52:
            require(!review.notice && review.measuringFullImpact,
                review.notice || "measurement ended before the scan audition");
            if (waveProposalImpact.progress <= 0.30 || review.preparingMix)
                return;
            if (!materialPlayer.active) {
                clickReview("auditionPlan-original");
                return;
            }
            if (!materialPlayer.firstDeviceReadWallMillis() || review.playingRole !== "original")
                return;
            facts.backgroundScanProgress = waveProposalImpact.progress;
            materialPlayer.armAuditionContinuityCheck();
            backgroundTarget = "edit";
            compareTo(backgroundTarget);
            stage = 51;
            break;
        case 51:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.preparingMix || review.playingRole !== backgroundTarget)
                return;
            require(review.measuringFullImpact && materialPlayer.active,
                "A/B stopped playing or replaced the active full mix measurement");
            backgroundSwitches.push({role: backgroundTarget, wall_ms: materialPlayer.firstDeviceReadWallMillis(),
                elapsed_ms: materialPlayer.firstDeviceReadWallMillis() - switchRequested,
                position_ms: review.activeAuditionStartMillis});
            if (backgroundSwitches.length < 6) {
                backgroundTarget = backgroundTarget === "edit" ? "original" : "edit";
                compareTo(backgroundTarget);
                return;
            }
            facts.backgroundAB = {device: readContinuity(6), switches: backgroundSwitches};
            stage = 25;
            break;
        case 25:
            if (review.measuringFullImpact)
                return;
            require(!review.notice && review.mixImpact && review.mixImpact.project_wide && review.hasTailCue,
                review.notice || "the full mix did not locate a late effect tail");
            facts.fullMixImpact = readMixImpact(facts.acceptedPlans.map(edit => edit.plan), true);
            facts.measurementFinishWallMillis = Date.now();
            facts.fullMixMeasurementMillis = facts.measurementFinishWallMillis - impactMeasureStarted;
            require(facts.fullMixImpact.tail_cue_frame >= facts.originalListeningEndMillis * 48
                && facts.fullMixImpact.outside.some(span => span.end_frame > (facts.originalListeningEndMillis + 500) * 48),
                "the full mix report did not extend beyond the original listening window");
            if (savedReviewMode === "keep") {
                facts.kept = {checked: review.includedClips.map(row => row.start), revision: assembly.document.revisionId};
                if (fixture[0].save_via_project_action) {
                    projectSaveCountBeforeReview = projectSaveCount;
                    require(shell.saveProject(false), "the project Save action could not keep the active review");
                    stage = 63;
                } else {
                    clickReview("keepDialogueReview");
                    stage = 61;
                }
            } else if (impactReuse) {
                reuseSmoke.begin();
                stage = 60;
            } else {
                auditionMeasuredTail();
            }
            break;
        case 61:
            if (review.running)
                return;
            require(!review.visible && shell.projectDirty && assembly.undoStack.length === undoCount
                && shell.assistantProposalIsCurrent(facts.entry.id, facts.entry.proposal),
                review.notice || "keeping the review changed the arrangement or lost the chat proposal");
            require(shell.saveProject(false), "could not save the still-unapplied review from the editor");
            stage = 2;
            break;
        case 62:
            if (review.measuringFullImpact)
                return;
            require(!review.notice && review.mixImpact && review.mixImpact.project_wide && !review.mixImpact.restored
                && waveProposalImpact.startedHandoffImpactScans() === 1,
                review.notice || "a changed selection did not complete a fresh scan");
            facts.changedSelectionScans = 1;
            require(review.previewIncludedDialogue() && review.mixImpact.measurement_id === facts.fullMixImpact.measurement_id,
                "the changed selection displaced the restored batch result");
            auditionMeasuredTail();
            break;
        case 63:
            require(!independentEditor.errorText && !(review.ready && review.notice),
                independentEditor.errorText || review.notice);
            if (projectSaveCount === projectSaveCountBeforeReview || independentEditor.busy)
                return;
            require(!review.visible && !shell.projectDirty && assembly.undoStack.length === undoCount
                && shell.assistantProposalIsCurrent(facts.entry.id, facts.entry.proposal),
                "saving from the review changed the arrangement or resolved its proposal");
            facts.savedFromReview = true;
            if (editReviewCase === "quiet-rekeep" || editReviewCase === "changed-batch") {
                const saved = JSON.parse(waveExternalAudioEdit.savedDialogueReview(facts.entry.id)).state;
                facts.keptAfterChange = {impact: saved.impact, checked: saved.checked.map(row => row.start_ms),
                    cue: saved.cue};
                if (editReviewCase === "quiet-rekeep") {
                    require(saved.impact && saved.impact.portable_key === fixture[0].kept_impact_key,
                        "keeping again before verification erased the completed full impact");
                    require(!facts.checkboxEnabledWhileSaving
                        && JSON.stringify(facts.checkedWhileSaving) === JSON.stringify(fixture[0].kept_checks),
                        "the repair selection changed while the older review was being saved");
                } else {
                    require(!saved.impact && saved.cue && saved.cue.start_ms === fixture[0].kept_checks[1],
                        "the changed selection saved an obsolete impact or lost its cue");
                }
            }
            finish();
            break;
        case 60:
            if (!reuseSmoke.advance())
                return;
            facts.impactReuse = reuseSmoke.facts;
            auditionMeasuredTail();
            break;
        case 26:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.preparingMix || review.playingRole !== "original" || !materialPlayer.firstDeviceReadWallMillis()
                || review.mixStartMillis + materialPlayer.position < review.tailCueMillis + 100)
                return;
            require(review.mixStartMillis + review.activeAuditionStartMillis === review.tailCueMillis,
                "the device started the tail at another timeline position");
            facts.tailAudition = {cue_ms: review.tailCueMillis};
            materialPlayer.armAuditionContinuityCheck();
            compareTo("edit");
            stage = 27;
            break;
        case 27:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.preparingMix || review.playingRole !== "edit" || !materialPlayer.active)
                return;
            facts.tailAudition.candidate_ms = review.mixStartMillis + review.activeAuditionStartMillis;
            facts.tailAudition.switch_ms = materialPlayer.firstDeviceReadWallMillis() - switchRequested;
            compareTo("original");
            stage = 28;
            break;
        case 28:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.preparingMix || review.playingRole !== "original" || !materialPlayer.active)
                return;
            facts.tailAudition.device = readContinuity(2);
            review.stopAudition();
            renderProbe("preview", review.mixReview.proposed_mix, false);
            stage = 18;
            break;
        case 18:
            if (soundAssemblyController.running) return;
            assertRender();
            if (++probeIndex < probes.length) { renderProbe("preview", review.mixReview.proposed_mix, false); return; }
            probeIndex = 0;
            clickReview("adoptTimelinePlan");
            require(review.accepting, review.notice || "review did not start atomic adoption");
            review.adopt();
            stage = 10;
            break;
        case 10: {
            if (review.accepting)
                return;
            require(!review.visible && assembly.undoStack.length === undoCount + 1,
                review.notice || "adoption should create one Undo entry");
            if (impactReuse)
                require(!waveProposalImpact.handoffImpactIsCurrent(facts.impactReuse.original_receipt),
                    "a closed review retained a full mix measurement");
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
            facts.untouchedTrackNames = before.tracks.filter(track => untouched.includes(track.id)).map(track => track.name);
            facts.trackProbes = [];
            const accepted = waveAssistant.exchanges.find(entry => entry.id === facts.entry.id);
            require(accepted && accepted.resolution === "applied" && acceptedRanges(accepted).length === expectedAdoptions,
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
            if (editReviewCase === "adopt") {
                finish();
                break;
            }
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
            renderTrackProbe(before);
            stage = 23;
            break;
        case 23:
            if (soundAssemblyController.running)
                return;
            assertRender();
            require(soundAssemblyController.stemCount === 12, "reference track export was incomplete");
            facts.trackProbes.push({before: soundAssemblyController.outputPath});
            renderTrackProbe(assembly.document);
            stage = 24;
            break;
        case 24:
            if (soundAssemblyController.running)
                return;
            assertRender();
            require(soundAssemblyController.stemCount === 12, "edited track export was incomplete");
            facts.trackProbes[probeIndex].after = soundAssemblyController.outputPath;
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
