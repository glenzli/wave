//! Packaged conversation, scene audition, adoption and portable delivery probe.
import QtQuick

Item {
    id: smoke
    visible: false
    required property var shell
    required property var assembly
    required property var review
    required property var dock
    required property string fixtureRoot
    required property string phase
    property int stage: 0
    property int ticks: 0
    property int undoBase: 0
    property string before: ""
    property string exchangeId: ""
    property var facts: ({})
    property string reportJson: ""

    function require(value, message): void {
        if (!value) throw new Error(message);
    }

    function control(item, name) {
        if (!item) return null;
        if (item.objectName === name && item.visible) return item;
        for (const child of item.children || []) {
            const found = control(child, name);
            if (found) return found;
        }
        return null;
    }

    function click(item, name): void {
        const button = control(item, name);
        require(button?.enabled, "Scene control unavailable: " + name);
        button.clicked();
    }

    function url(name: string): string { return "file://" + fixtureRoot + "/" + name; }
    function finish(): void { reportJson = JSON.stringify({ok: true, facts}); }
    function entry() { return waveAssistant.exchanges.find(item => item.id === exchangeId); }

    function delivery(directory: string, revision: var): void {
        soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        soundAssemblyController.exportDeliveryPackage(revision, url(directory));
        require(soundAssemblyController.running, soundAssemblyController.errorText || "The scene export did not start.");
    }

    function verifyDelivery(key: string): void {
        require(soundAssemblyController.hasResult && !soundAssemblyController.errorText,
            soundAssemblyController.errorText || "The scene export failed.");
        facts[key] = soundAssemblyController.outputPath;
    }

    function setup(): void {
        const names = ["Dialogue", "Hall ambience", "Room tone", "Unrelated foley"];
        const sources = ["01 Voice", "02 Hall", "03 Room", "04 Foley"];
        require(assembly.tracks.length === 4, "The scene fixture needs four tracks.");
        assembly.mutate(next => {
            for (let index = 0; index < sources.length; ++index) {
                const track = next.tracks.find(item => item.name.startsWith(sources[index]));
                require(track, "A synthetic source is missing.");
                track.name = names[index];
            }
            next.name = "Through the doorway";
            next.master.limiterEnabled = false;
        });
        require(shell.flushDrafts(), "Could not checkpoint the synthetic scene.");
        shell.saveProjectTo(url("Original.wave"));
    }

    function step(): void {
        require(!independentEditor.errorText, independentEditor.errorText);
        switch (stage) {
        case 0: {
            if (!shell.ready || independentEditor.busy || shell.assets.length < 4)
                return;
            shell.showMultitrack();
            if (phase === "scene-prepare") {
                setup();
                stage = 1;
                return;
            }
            if (phase === "scene-reopen") {
                const applied = waveAssistant.exchanges.find(item =>
                    item.resolution === "applied" && shell.assistantUsesSceneReview(item.proposal));
                require(applied && assembly.tracks.length === 6, "The applied scene and its receipt did not reopen.");
                require(!shell.applyAssistantProposal(applied.id, applied.proposal), "An applied scene was repeatable.");
                facts.reopenedExchangeId = applied.id;
                delivery("reopened", assembly.document);
                stage = 2;
                return;
            }
            require(phase === "scene-review" && assembly.tracks.length === 4, "The original scene did not reopen.");
            const track = assembly.tracks.findIndex(item => item.name === "Dialogue");
            require(track >= 0, "The dialogue track is missing.");
            assembly.selectClip(track, assembly.tracks[track].clips[0].id);
            assembly.selectTimeRange(900, 12300);
            shell.assistantVisible = true;
            dock.wholeProject = false;
            dock.includeTranscript = false;
            waveAssistant.loadModels(waveAssistantValidation);
            stage = 3;
            return;
        }
        case 1:
            if (independentEditor.busy) return;
            require(independentEditor.projectPath.endsWith("/Original.wave"), "The original scene was not saved.");
            delivery("original", assembly.document);
            stage = 2;
            return;
        case 2:
            if (soundAssemblyController.running) return;
            verifyDelivery("package");
            finish();
            return;
        case 3: {
            if (waveAssistant.busy) return;
            const rows = waveAssistant.models[waveAssistantValidation]?.models || [];
            const model = waveAssistantTestModel ? rows.find(row => row.model === waveAssistantTestModel)
                : rows.find(row => row.isDefault) || rows[0];
            require(model, waveAssistant.modelErrors[waveAssistantValidation] || "The requested conversation model is unavailable.");
            waveAssistant.selectModel(waveAssistantValidation, model.model, waveAssistantTestEffort || model.defaultReasoningEffort || "");
            facts.provider = waveAssistantValidation;
            facts.model = model.model;
            const field = control(dock, "waveConversationComposer");
            require(field, "The Wave conversation composer is not visible.");
            const context = shell.assistantContext("selection", false);
            require(!context.transcript.length && !JSON.stringify(context.state).includes(fixtureRoot),
                "Only synthetic scene metadata should be sent.");
            field.text = waveDialogueFixture.prompt;
            dock.send();
            require(!field.text, "The Wave conversation did not submit the scene request.");
            stage = 4;
            return;
        }
        case 4: {
            if (waveAssistant.busy) return;
            const last = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
            require(last?.status === "completed" && shell.assistantUsesSceneReview(last.proposal),
                waveAssistant.error || last?.error || ("The conversation did not stage a scene: " + (last?.reply || "")));
            exchangeId = last.id;
            facts.exchangeId = exchangeId;
            facts.reply = last.reply;
            facts.plan = last.proposal.edits[0].plan;
            const card = control(dock, "applyAssistantTurn");
            if (!card?.enabled) return;
            before = assembly.authoredJson(assembly.document);
            undoBase = assembly.undoStack.length;
            card.clicked();
            require(review.visible && review.scene && review.mixReview.proposed_mix.tracks.length === 6,
                dock.notice || "The conversation card did not open a full-mix scene.");
            click(review.contentItem, "auditionPlan-original");
            stage = 5;
            return;
        }
        case 5:
            require(!review.notice, review.notice);
            if (!review.heardOriginal || review.preparingMix) return;
            materialPlayer.armAuditionContinuityCheck();
            click(review.contentItem, "auditionPlan-edit");
            stage = 6;
            return;
        case 6: {
            require(!review.notice, review.notice);
            if (review.playingRole !== "edit" || review.preparingMix) return;
            const device = materialPlayer.finishAuditionContinuityCheck();
            require(device.switches >= 1 && device.missing_frames === 0 && device.max_frame_delta === 0,
                "The scene A/B switch changed the device position or padded audio.");
            facts.continuity = device;
            review.stopAudition();
            click(review.contentItem, "auditionPlan-edit");
            stage = 7;
            return;
        }
        case 7:
            require(!review.notice, review.notice);
            if (!review.heardEdit || !review.auditioned) return;
            require(!review.mixImpact || review.mixImpact.project_wide,
                "Scene review displayed a window-relative tail before measuring the complete mix.");
            facts.heardBothTransitions = true;
            click(review.contentItem, "measureFullMixImpact");
            stage = 8;
            return;
        case 8:
            require(!review.notice, review.notice);
            if (review.measuringFullImpact) return;
            require(review.mixImpact?.project_wide && !review.mixImpact.unavailable, "Scene impact was not measured.");
            facts.impact = review.mixImpact;
            shell.independentSmokeCapturePath = fixtureRoot + "/Full mix impact.png";
            review.stopAudition();
            delivery("candidate", review.mixReview.proposed_mix);
            stage = 9;
            return;
        case 9:
            if (soundAssemblyController.running) return;
            verifyDelivery("candidatePackage");
            click(review.contentItem, "adoptTimelinePlan");
            require(entry()?.resolution === "applied" && assembly.undoStack.length === undoBase + 1,
                review.notice || "Scene adoption did not create one Undo entry.");
            facts.applied = true;
            require(shell.flushDrafts(), "The adopted scene did not checkpoint.");
            shell.saveProjectTo(url("Adopted.wave"));
            stage = 10;
            return;
        case 10:
            if (independentEditor.busy) return;
            require(independentEditor.projectPath.endsWith("/Adopted.wave"), "The adopted scene was not saved.");
            assembly.undo();
            require(assembly.authoredJson(assembly.document) === before, "One Undo did not restore the scene.");
            facts.singleUndo = true;
            require(shell.flushDrafts(), "The undone mix did not checkpoint.");
            delivery("undone", assembly.document);
            stage = 11;
            return;
        case 11:
            if (soundAssemblyController.running) return;
            verifyDelivery("undoPackage");
            finish();
            return;
        }
    }

    Timer {
        interval: 80
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                smoke.require(++smoke.ticks < 4000, "Scene rehearsal timed out.");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
