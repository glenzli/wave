//! Native workflow probes on the repository's isolated interview and music fixtures.
import QtQuick
import EchoDesktop

Item {
    id: smoke
    visible: false
    required property var shell
    required property var assembly
    required property var review
    required property string phase
    required property string fixtureRoot
    readonly property var fixture: waveDialogueFixture
    property int stage: 0
    property int ticks: 0
    property int jobIndex: 0
    property int reviewIndex: 0
    property int undoBase: 0
    property var facts: ({})
    property string previousId: ""
    property string before: ""
    property string reportJson: ""

    function require(value, message) {
        if (!value) throw new Error(message);
    }

    function asset(file) {
        return shell.assets.find(item => String(item.path).endsWith("/" + file));
    }

    function saved(name) {
        return "file://" + fixtureRoot + "/" + fixture.kind + "-" + name + ".wave";
    }

    function finish() {
        reportJson = JSON.stringify({ok: true, facts: facts});
    }

    function reflectGeometry() {
        facts.tracks = assembly.tracks.length;
        facts.clips = assembly.totalClipCount();
        facts.durationMillis = assembly.durationMillis;
    }

    function prepareInterview() {
        assembly.mutate(document => {
            for (const item of fixture.tracks) {
                const track = document.tracks.find(track => track.name === item.track);
                const source = asset(item.file);
                require(track && source, "synthetic speaker take was not imported");
                for (const clip of track.clips) {
                    require(clip.sourceEndMillis <= source.durationMillis, "speaker take cannot preserve the clip bounds");
                    clip.assetId = source.id;
                    clip.adjustmentRevisionId = 0;
                }
            }
        });
        require(shell.flushDrafts(), "could not save speaker track changes");
        stage = 2;
    }

    function prepareMusic() {
        const ids = fixture.tracks.map(track => asset(track.file).id);
        const revision = backend.createSoundAssembly("Original multitrack arrangement", ids, "layered");
        require(revision && !revision.error, revision && revision.error || "music arrangement could not be created");
        assembly.loadRevision(revision);
        assembly.mutate(document => {
            document.markers = fixture.sections.map(section => ({id:backend.newAssemblyObjectId(),
                startMillis:section[0],endMillis:section[1],name:section[2]}));
        });
        require(shell.flushDrafts(), "could not save original arrangement markers");
        independentEditor.saveProject(saved("prepared"));
        stage = 4;
    }

    function finishPreparation() {
        if (independentEditor.busy) return;
        require(!independentEditor.errorText, independentEditor.errorText);
        reflectGeometry();
        facts.localTranscriptions = jobIndex;
        finish();
    }

    function openProposal(entry: var): void {
        require(entry && entry.status === "completed" && entry.proposal && entry.proposal.edits.length > 0,
            entry && (entry.error || entry.reply) || "the real model did not stage a rough cut");
        facts.proposed = entry.proposal.edits;
        require(shell.applyAssistantProposal(entry.id, entry.proposal), "could not open the chat proposal in the rough-cut review");
        review.adopt();
        require(review.visible && assembly.authoredJson(assembly.document) === before, "a cut applied before review");
        stage = 7;
    }

    function step() {
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy || (fixture.kind === "interview" && !assembly.hasDocument)) return;
            shell.showMultitrack();
            if (phase.endsWith("-prepare")) {
                if (fixture.kind === "interview") {
                    require(assembly.durationMillis === 2700000 && assembly.tracks.length === 12
                        && assembly.totalClipCount() === 344, "the retained 344-clip synthetic interview is required");
                    if (fixture.resumePrepare) {
                        stage = 2;
                    } else {
                        independentEditor.importAudio(fixture.tracks.map(track => "file://" + fixtureRoot + "/inputs/" + track.file));
                        stage = 1;
                    }
                } else {
                    prepareMusic();
                }
                return;
            }
            if (phase.endsWith("-reopen")) {
                const entry = waveAssistant.exchanges.find(exchange => exchange.resolution === "applied" && exchange.proposal
                    && exchange.proposal.edits.some(edit => edit.operation === "rough_cut"));
                require(entry && !shell.applyAssistantProposal(entry.id, entry.proposal), "completed rough cut reopened as actionable or lost its receipt");
                require(entry.applied_rough_cut_ranges && entry.applied_rough_cut_ranges.length > 0,
                    "the chosen cut ranges did not reopen");
                facts.appliedRanges = entry.applied_rough_cut_ranges;
                reflectGeometry();
                facts.reopened = true;
                finish();
                return;
            }
            require(assembly.hasDocument, "prepared rough-cut project is missing");
            reflectGeometry();
            before = assembly.authoredJson(assembly.document);
            undoBase = assembly.undoStack.length;
            shell.assistantVisible = true;
            if (fixture.resumeReview) {
                const entry = waveAssistant.exchanges.filter(exchange => !exchange.resolution && exchange.proposal
                    && exchange.proposal.edits.some(edit => edit.operation === "rough_cut")).pop();
                facts.model = entry && entry.model || waveAssistantTestModel;
                facts.provider = waveAssistantValidation;
                facts.resumedProposal = true;
                openProposal(entry);
                return;
            }
            waveAssistant.loadModels(waveAssistantValidation);
            stage = 5;
            break;
        case 1:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            shell.refreshSources();
            prepareInterview();
            break;
        case 2: {
            if (jobIndex === fixture.jobs.length) {
                independentEditor.saveProject(saved("prepared"));
                stage = 4;
                return;
            }
            const job = fixture.jobs[jobIndex];
            const source = asset(job.file);
            if (backend.selectionTranscripts(source.id).some(record => record.start_millis === job.start && record.end_millis === job.end)) {
                ++jobIndex;
                return;
            }
            selectionTranscription.request(source.id, job.start, job.end, inferencePrefs.runtimeEndpoint, "rough-cut-" + jobIndex);
            stage = 3;
            break;
        }
        case 3: {
            if (selectionTranscription.running) return;
            const source = asset(fixture.jobs[jobIndex].file);
            require(!selectionTranscription.errorText && selectionTranscription.resultJson,
                selectionTranscription.errorText || "the local transcription result is missing");
            require(!backend.acceptSelectionTranscript(source.id, selectionTranscription.resultJson), "the native transcript could not be stored");
            ++jobIndex;
            stage = 2;
            break;
        }
        case 4:
            finishPreparation();
            break;
        case 5: {
            if (waveAssistant.busy) return;
            const catalog = waveAssistant.models[waveAssistantValidation];
            const models = catalog && catalog.models || [];
            const model = waveAssistantTestModel ? models.find(item => item.model === waveAssistantTestModel)
                : models.find(item => item.isDefault) || models[0];
            require(model, waveAssistant.modelErrors[waveAssistantValidation] || "the real model is unavailable");
            waveAssistant.selectModel(waveAssistantValidation, model.model, waveAssistantTestEffort || model.defaultReasoningEffort || "");
            const context = shell.assistantContext("project", fixture.kind === "interview");
            require(context, "the AI conversation has no project context");
            if (fixture.kind === "interview") {
                require(context.transcript.length >= fixture.jobs.length && new Set(context.transcript.map(item => item.speaker)).size === 2,
                    "the conversation did not receive both aligned speaker transcripts");
                facts.passages = context.transcript;
            } else {
                require(context.transcript.length === 0 && context.state.roughCutSections.length === fixture.sections.length,
                    "the music arrangement evidence is missing");
                facts.sections = context.state.roughCutSections;
            }
            facts.model = model.model;
            facts.provider = waveAssistantValidation;
            const entries = waveAssistant.exchanges;
            previousId = entries.length ? entries[entries.length - 1].id : "";
            waveAssistant.send(fixture.prompt, context);
            stage = 6;
            break;
        }
        case 6: {
            if (waveAssistant.busy) return;
            const entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
            if (!entry || entry.id === previousId) {
                require(!waveAssistant.error, waveAssistant.error);
                return;
            }
            openProposal(entry);
            break;
        }
        case 7:
            if (!review.visible) return;
            review.focusRange(reviewIndex);
            review.audition("original");
            stage = 8;
            break;
        case 8:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.pendingRole || !review.rows[reviewIndex].heardOriginal) return;
            review.audition("cut");
            stage = 9;
            break;
        case 9:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.pendingRole || !review.rows[reviewIndex].heardCut) return;
            ++reviewIndex;
            if (reviewIndex < review.rows.length) { stage = 7; return; }
            require(review.readyToApply, "auditioned cuts cannot be selected");
            review.setIncluded(review.rows.length - 1, false);
            require(review.included.length === review.rows.length - 1, "deselecting a cut had no effect");
            if (review.rows.length < 3) review.setIncluded(review.rows.length - 1, true);
            facts.accepted = review.included.map(row => row.edit);
            facts.deviceAuditions = reviewIndex * 2;
            review.adopt();
            require(!review.visible && assembly.undoStack.length === undoBase + 1,
                review.notice || "selective rough cut did not apply as a single edit");
            const applied = waveAssistant.exchanges.filter(entry => entry.resolution === "applied" && entry.proposal
                && entry.proposal.edits.some(edit => edit.operation === "rough_cut")).pop();
            require(applied && JSON.stringify(applied.applied_rough_cut_ranges.map(range => [range.startMs, range.endMs]))
                === JSON.stringify(facts.accepted.map(edit => [edit.start_ms, edit.end_ms])), "the receipt differs from the selected cuts");
            const adopted = assembly.authoredJson(assembly.document);
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === before, "undo did not restore the original arrangement");
            assembly.redo();
            require(assembly.authoredJson(assembly.document) === adopted && shell.flushDrafts(), "redo did not restore the reviewed cut");
            facts.singleUndoRedo = true;
            reflectGeometry();
            independentEditor.saveProject(saved("adopted"));
            stage = 10;
            break;
        case 10:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            finish();
            break;
        }
    }

    Timer {
        interval: 150
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                if (++smoke.ticks > 5400) throw new Error("rough-cut smoke timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
