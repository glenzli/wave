//! Native workflow probes on the repository's isolated interview and music fixtures.
import QtQuick
import EchoDesktop

Item {
    id: smoke
    visible: false
    required property var shell
    required property var assembly
    required property var review
    required property var rhythm
    required property string phase
    required property string fixtureRoot
    readonly property var fixture: waveDialogueFixture || ({})
    readonly property bool rhythmMusic: fixture.kind === "rhythm"
    property int stage: 0
    property int ticks: 0
    property int jobIndex: 0
    property int reviewIndex: 0
    property int undoBase: 0
    property var facts: ({})
    property string previousId: ""
    property string before: ""
    property int switchAt: 0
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

    function deliveryFolder() {
        require(shell.exportAudio(), "could not open the production delivery dialog");
        const dialog = assembly.deliveryDialog;
        require(dialog.visible && dialog.applyPreset("package"), "complete delivery is unavailable");
        const folder = phase.endsWith("-review") ? "delivery-before-close" : "delivery";
        dialog.destination = "file://" + fixtureRoot + "/" + folder;
        require(dialog.requestExport(), "could not submit the complete delivery");
    }

    function findControl(item, name) {
        if (item.objectName === name) return item;
        for (const child of item.children || []) {
            const found = findControl(child, name);
            if (found) return found;
        }
        return null;
    }

    function pressReviewControl(name: string): void {
        const button = findControl(review.contentItem, name);
        require(button?.visible && button.enabled, "review control unavailable: " + name);
        button.clicked();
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
        if (rhythmMusic) {
            const dock = findControl(shell.contentItem, "waveAssistantSidebar");
            const button = dock && findControl(dock, "applyAssistantTurn");
            if (!button?.visible || !button.enabled) return;
            facts.reviewAction = button.text;
            button.clicked();
        } else {
            require(shell.applyAssistantProposal(entry.id, entry.proposal), "could not open the chat proposal in the rough-cut review");
        }
        review.adopt();
        require(review.visible && assembly.authoredJson(assembly.document) === before, "a cut applied before review");
        if (rhythmMusic) {
            require(review.musicEdit && review.candidate && review.musicEdit.target_ms === fixture.targetMs,
                review.notice || "the model did not propose the requested exact-length music edit");
            require(review.docked && review.parent === review.dockAnchor && !review.dim,
                "music review obscured the timeline instead of opening in the conversation column");
            require(fixture.keepBars.every(bar => review.musicEdit.keep_bars.includes(bar)
                && review.musicEdit.cuts.every(cut => bar < cut.bars.first_bar || bar > cut.bars.last_bar)),
                "the model did not protect the designated downbeat and ending");
            facts.review = {target_ms: review.musicEdit.target_ms, cuts: review.musicEdit.cuts,
                keep_bars: review.musicEdit.keep_bars, joins: review.musicJoins, reason: review.musicEdit.reason};
            facts.reply = entry.reply;
            pressReviewControl("roughCutOriginalMix");
            stage = 22;
        } else {
            stage = 7;
        }
    }

    function finishMusicReview() {
        const expected = assembly.authoredJson(review.candidate);
        require(review.readyToApply, "both music versions must be heard before adoption");
        pressReviewControl("applyRoughCutReview");
        require(!review.visible && assembly.undoStack.length === undoBase + 1
            && assembly.authoredJson(assembly.document) === expected && assembly.durationMillis === fixture.targetMs,
            "the auditioned music cut did not apply as one edit");
        require(!assembly.reviewSourceRange, "the adopted source range stayed highlighted");
        const entry = waveAssistant.exchanges.find(e => e.resolution === "applied"
            && e.proposal?.edits.some(edit => edit.operation === "music_cut"));
        require(entry && entry.applied_rough_cut_ranges.length === facts.review.cuts.length,
            "the adopted cuts were not recorded in the chat");
        assembly.undo();
        require(assembly.authoredJson(assembly.document) === before,
            "one undo did not restore all original stems");
        assembly.redo();
        require(assembly.authoredJson(assembly.document) === expected && shell.flushDrafts(),
            "redo did not restore the previewed music cut");
        reflectGeometry();
        facts.singleUndoRedo = true;
        shell.saveProjectTo(saved("adopted"));
        stage = 10;
    }

    function step() {
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy || (fixture.kind === "interview" && !assembly.hasDocument)) return;
            shell.showMultitrack();
            if (phase.endsWith("-prepare")) {
                if (rhythmMusic) {
                    if (!assembly.hasDocument) return;
                    require(rhythm.present("", "project", null) && rhythm.reviewTake(null, fixture.manifest, 0),
                        rhythm.notice || "could not open the Rhythm stem import");
                    stage = 20;
                } else if (fixture.kind === "interview") {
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
                    && exchange.proposal.edits.some(edit => edit.operation === (rhythmMusic ? "music_cut" : "rough_cut")));
                require(entry && !shell.applyAssistantProposal(entry.id, entry.proposal), "completed rough cut reopened as actionable or lost its receipt");
                require(entry.applied_rough_cut_ranges && entry.applied_rough_cut_ranges.length > 0,
                    "the chosen cut ranges did not reopen");
                facts.appliedRanges = entry.applied_rough_cut_ranges;
                reflectGeometry();
                facts.reopened = true;
                if (rhythmMusic) {
                    require(assembly.durationMillis === fixture.targetMs && assembly.tracks.length === fixture.stemCount,
                        "the reopened music is misaligned");
                    deliveryFolder();
                    stage = 27;
                } else {
                    finish();
                }
                return;
            }
            if (phase.endsWith("-reference")) {
                reflectGeometry();
                deliveryFolder();
                stage = 27;
                return;
            }
            require(assembly.hasDocument, "prepared rough-cut project is missing");
            reflectGeometry();
            before = assembly.authoredJson(assembly.document);
            undoBase = assembly.undoStack.length;
            shell.assistantVisible = true;
            if (rhythmMusic && phase.endsWith("-review")) {
                const compact = fixture.targetMs === 15000;
                Theme.mode = compact ? Theme.AppearanceMode.Dark : Theme.AppearanceMode.Light;
                if (compact) {
                    shell.width = shell.minimumWidth;
                    shell.height = shell.minimumHeight;
                }
            }
            if (fixture.resumeReview) {
                const entry = waveAssistant.exchanges.filter(exchange => !exchange.resolution && exchange.proposal
                    && exchange.proposal.edits.some(edit => edit.operation === (rhythmMusic ? "music_cut" : "rough_cut"))).pop();
                facts.model = entry && entry.model || waveAssistantTestModel;
                facts.provider = waveAssistantValidation;
                facts.resumedProposal = true;
                stage = 6;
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
            const context = shell.assistantContext(rhythmMusic ? "music" : "project", fixture.kind === "interview");
            require(context, "the AI conversation has no project context");
            if (fixture.kind === "interview") {
                require(context.transcript.length >= fixture.jobs.length && new Set(context.transcript.map(item => item.speaker)).size === 2,
                    "the conversation did not receive both aligned speaker transcripts");
                facts.passages = context.transcript;
            } else {
                require(!(context.transcript?.length) && context.state.roughCutSections.length === fixture.sections.length,
                    "the music arrangement evidence is missing");
                facts.sections = context.state.roughCutSections;
                if (rhythmMusic) {
                    require(context.state.musicCutGrid?.bar_count === fixture.barCount
                        && context.state.musicCutGrid.tempo_bpm === fixture.tempo,
                        "the chat did not receive the verified Rhythm timing");
                    require(Object.keys(context.state).sort().join(",") === "musicCutGrid,roughCutSections,title,tracks"
                        && context.state.tracks.every(track => Object.keys(track).join(",") === "name")
                        && context.state.roughCutSections.every(section => Object.keys(section).sort().join(",") === "endMs,label,startMs"),
                        "the music conversation included data beyond score metadata");
                    facts.grid = context.state.musicCutGrid;
                }
            }
            facts.model = model.model;
            facts.provider = waveAssistantValidation;
            const entries = waveAssistant.exchanges;
            previousId = entries.length ? entries[entries.length - 1].id : "";
            if (rhythmMusic) {
                const dock = findControl(shell.contentItem, "waveAssistantSidebar");
                const field = dock && findControl(dock, "waveConversationComposer");
                require(dock?.visible && field?.visible, "the Wave conversation is not open");
                dock.wholeProject = true;
                dock.musicOnly = true;
                dock.includeTranscript = false;
                field.text = fixture.prompt;
                dock.send();
                require(!field.text, "the Wave conversation did not send the request");
            } else {
                waveAssistant.send(fixture.prompt, context);
            }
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
            if (rhythmMusic) {
                deliveryFolder();
                stage = 27;
            } else {
                finish();
            }
            break;
        case 20:
            if (rhythm.transferring) return;
            require(rhythm.review?.manifest?.tracks.length === fixture.stemCount && rhythm.adopt(),
                rhythm.notice || "could not adopt the actual Rhythm stems");
            stage = 21;
            break;
        case 21:
            if (rhythm.transferring) return;
            require(!rhythm.notice && assembly.tracks.length === fixture.stemCount + 1,
                rhythm.notice || "the Rhythm import did not finish");
            // The empty audition project starts with one silent bootstrap clip.
            assembly.mutate(document => {
                document.tracks.shift();
                document.name = fixture.title;
                document.markers = fixture.sections.map(section => ({id:backend.newAssemblyObjectId(),
                    startMillis:section[0],endMillis:section[1],name:section[2]}));
            });
            require(shell.flushDrafts() && shell.rhythmMusicGrid()?.bar_count === fixture.barCount,
                "the adopted package could not be used as an aligned score");
            shell.saveProjectTo(saved("prepared"));
            stage = 4;
            break;
        case 22:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!review.heardMusicOriginal || materialPlayer.position < 350) return;
            if (!facts.returnedToConversation) {
                pressReviewControl("closeRoughCutReview");
                require(!review.visible && !assembly.reviewSourceRange && assembly.authoredJson(assembly.document) === before,
                    "returning to the conversation changed the project or left review state behind");
                facts.returnedToConversation = true;
                stage = 6;
                return;
            }
            facts.originalFirstFrame = materialPlayer.firstDeviceReadStartFrame();
            materialPlayer.armAuditionContinuityCheck();
            switchAt = materialPlayer.position;
            pressReviewControl("roughCutCandidateMix");
            stage = 23;
            break;
        case 23:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (!review.heardMusicCut || materialPlayer.position < switchAt + 150) return;
            switchAt = materialPlayer.position;
            pressReviewControl("roughCutOriginalMix");
            stage = 24;
            break;
        case 24: {
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.musicPlayback.playingRole !== "original" || materialPlayer.position < switchAt + 150) return;
            const device = materialPlayer.finishAuditionContinuityCheck();
            require(device.switches === 2 && device.missing_frames === 0 && device.max_frame_delta === 0,
                "the live full-mix A/B did not keep its device frames");
            facts.musicAB = device;
            facts.seamsAuditioned = [];
            stage = 25;
            break;
        }
        case 25:
            if (reviewIndex === review.musicJoins.length) {
                shell.independentSmokeCapturePath = fixtureRoot + "/music-review.png";
                stage = 29;
                return;
            }
            review.stopAudition();
            pressReviewControl("roughCutJoin-" + reviewIndex);
            const range = assembly.reviewSourceRange;
            const cut = review.rows[reviewIndex].edit;
            require(range?.start === cut.start_ms && range.end === cut.end_ms,
                "the timeline did not highlight the cut's original source range");
            pressReviewControl("roughCutCandidateMix");
            stage = 26;
            break;
        case 26:
            require(!review.notice && !materialPlayer.errorText, review.notice || materialPlayer.errorText);
            if (review.musicPlayback.playingRole !== "candidate"
                || materialPlayer.firstDeviceReadWallMillis() <= 0
                || materialPlayer.position < review.musicJoins[reviewIndex] + 200) return;
            require(materialPlayer.firstDeviceReadStartFrame() === Math.max(0, review.musicJoins[reviewIndex] - 750) * 48,
                "the join audition did not start at its expected frame");
            facts.seamsAuditioned.push(review.musicJoins[reviewIndex++]);
            stage = 25;
            break;
        case 27:
            if (assembly.deliveryController.running) return;
            require(assembly.deliveryController.hasResult, assembly.deliveryController.errorText || "music delivery did not finish");
            facts.delivery = assembly.deliveryController.outputPath;
            facts.stemCount = assembly.deliveryController.stemCount;
            finish();
            break;
        case 29:
            if (shell.independentSmokeCapturePath) return;
            require(shell.independentSmokeCaptureSucceeded, "could not capture the conversation with its timeline");
            finishMusicReview();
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
