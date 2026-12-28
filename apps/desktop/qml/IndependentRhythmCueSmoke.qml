//! Runs against the packaged editor with actual local task bundles and output.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property var rhythm
    required property var vox
    required property string fixtureRoot
    required property string phase
    property string reportJson: ""
    property int stage: 0
    property int ticks: 0
    property real auditionAt: 0
    property int switchPosition: 0
    property var before: null
    property var evidence: ({})
    property real transferAt: 0
    property real lastPulse: 0
    property real longestPulseGap: 0
    property int expectedTracks: 0
    property int undoBeforeAdoption: 0
    property var interviewLanes: []
    readonly property string directory: "file://" + fixtureRoot + "/"
    readonly property string workflow: phase.slice("collaboration-".length)
    readonly property bool isVoice: workflow.startsWith("voice-") || workflow === "long-voice"
    readonly property bool update: workflow === "rhythm-update" || workflow === "rhythm-edited-update"
    readonly property bool transferRoundtrip: workflow === "rhythm-transfer-roundtrip"
    function check(value, message) {
        if (!value) throw new Error(message);
    }
    function finish() {
        evidence.ok = true;
        reportJson = JSON.stringify(evidence);
        stage = 9;
    }
    function snapshot() { return assembly.authoredJson(assembly.document); }
    function audition(role) {
        auditionAt = Date.now();
        if (isVoice) vox.auditionMix(role);
        else rhythm.audition(role);
    }
    function isAudible(role, atLeast) {
        return (isVoice ? vox.playingMix : rhythm.playingRole) === role
            && materialPlayer.active && materialPlayer.position >= atLeast
            && materialPlayer.firstDeviceReadWallMillis() > 0;
    }
    function switchAudition(role) {
        switchPosition = materialPlayer.position;
        const time = isVoice ? vox.auditionMillis : rhythm.auditionMillis;
        audition(role);
        const resumed = isVoice ? vox.auditionMillis : rhythm.auditionMillis;
        check(Math.abs(resumed - time) <= 80, "mix switch moved the listening position");
    }
    function prepare() {
        if (stage === 0) {
            if (shell.assets.length < 2) return;
            shell.showMultitrack();
            check(assembly.hasDocument && assembly.tracks.length === 2, "open two-track fixture");
            before = snapshot();
            assembly.selectTimeRange(2000, 18000);
            check(shell.startAssistantWorkflow({action:"rhythm_cue", scope:"selection",
                action_text:"Make an original 8-bar, 120 BPM cue with keys and bass."},
                shell.assistantContext("selection", false)), "open Rhythm from the assistant action");
            rhythm.includeTimingMix = true;
            const result = rhythm.createRequest();
            check(result && result.request, rhythm.notice);
            check(result.request.start_ms === 2000 && result.request.end_ms === 18000, "Rhythm range");
            evidence.rhythm_request_id = result.request.request_id;
            stage = 1;
        } else if (stage === 1 && !rhythm.renderingFor) {
            check(waveCollaborationGuide.hasResult, waveCollaborationGuide.errorText);
            evidence.rhythm_guide = waveCollaborationGuide.outputPath;
            rhythm.close();
            check(shell.startAssistantWorkflow({action:"vox_dubbing", scope:"project",
                action_text:"Welcome to the studio. Today we will test a complete voice handoff."},
                shell.assistantContext("project", false)), "open Vox from the assistant action");
            const target = vox.placement();
            check(target && target.start_ms === 0 && target.end_ms === assembly.durationMillis
                && target.mode === "overlay", "Vox full-program overlay range");
            const result = vox.createRequestForCurrent(target, "Welcome to the studio.", "", false, true);
            check(result && result.request, vox.errorText);
            evidence.overlay_request = String(result.request_path);
            stage = 2;
        } else if (stage === 2 && !vox.renderingGuideFor) {
            check(waveCollaborationGuide.hasResult && !vox.errorText, vox.errorText || waveCollaborationGuide.errorText);
            vox.close();
            assembly.selectClip(0, assembly.tracks[0].clips[0].id);
            assembly.selectTimeRange(1000, 3500);
            check(shell.startAssistantWorkflow({action:"vox_dubbing", scope:"selection",
                action_text:"Welcome to the studio."}, shell.assistantContext("selection", false)),
                "open selected dialogue request");
            const target = vox.placement();
            check(target && target.mode === "replace" && target.start_ms === 1000 && target.end_ms === 3500,
                "Vox interview replacement range");
            const replacement = vox.createRequestForCurrent(target, "Welcome to the studio.", "", false, true);
            check(replacement && replacement.request, vox.errorText);
            evidence.replace_request = String(replacement.request_path);
            stage = 3;
        } else if (stage === 3 && !vox.renderingGuideFor) {
            check(waveCollaborationGuide.hasResult && !vox.errorText, vox.errorText || waveCollaborationGuide.errorText);
            check(snapshot() === before, "guide renders changed the timeline");
            vox.close();
            independentEditor.saveProject(directory + "original.wave");
            stage = 4;
        } else if (stage === 4) {
            check(!independentEditor.errorText, independentEditor.errorText);
            evidence.project = independentEditor.projectPath;
            soundAssemblyController.exportAssembly(assembly.document, directory + "original.wav");
            stage = 5;
        } else if (stage === 5 && !soundAssemblyController.running) {
            check(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            finish();
        }
    }
    function beginReview() {
        before = assembly.copyAssembly(assembly.document);
        if (isVoice) {
            check(vox.present(), vox.errorText);
            const mode = workflow === "long-voice" ? "overlay" : workflow.slice("voice-".length);
            const task = vox.tasks.find(item => item.status === "returned" && item.request.mode === mode);
            check(task && vox.reviewRequest(task.request.request_id), vox.errorText || "Vox return unavailable");
            check(!!vox.reviewed.mix, "Vox mixture missing");
            if (workflow === "long-voice") {
                evidence.start_at_ms = Math.round(assembly.durationMillis * 0.8);
                assembly.seekTo(evidence.start_at_ms);
            }
        } else {
            check(rhythm.present(), rhythm.notice);
            if (workflow === "rhythm-standalone") {
                assembly.seekTo(1000);
                check(rhythm.reviewTake("", waveDialogueFixture.rhythmManifest, assembly.playheadMillis), rhythm.notice);
            } else {
                const task = rhythm.tasks.find(item => item.status === "return_available");
                check(task && rhythm.reviewTake(task.request.request_id, "", undefined), rhythm.notice || "Rhythm return unavailable");
            }
            stage = 8;
            return;
        }
        audition("original");
        stage = 1;
    }
    function finishReturn() {
        check(assembly.undoStack.length === undoBeforeAdoption + 1, "adoption must be one undo");
        const applied = snapshot();
        if (!isVoice) {
            check(JSON.stringify(assembly.tracks[0]) === JSON.stringify(before.tracks[0])
                && JSON.stringify(assembly.tracks[1]) === JSON.stringify(before.tracks[1]),
                "Rhythm altered existing interview tracks");
            if (update) {
                check(assembly.tracks.length === before.tracks.length, "cue update duplicated tracks");
                for (let index = 2; index < before.tracks.length; index++) {
                    const after = assembly.tracks[index];
                    const retainedClip = Object.assign({}, before.tracks[index].clips[0],
                        {assetId: after.clips[0].assetId});
                    check(after.id === before.tracks[index].id
                        && after.gainCentibels === before.tracks[index].gainCentibels
                        && JSON.stringify(after.clips[0]) === JSON.stringify(retainedClip),
                        "cue update changed Wave placement or mixer settings");
                }
            }
        }
        assembly.undo();
        check(snapshot() === assembly.authoredJson(before), "undo did not restore the timeline");
        assembly.redo();
        check(snapshot() === applied && shell.flushDrafts(), "redo did not restore the adopted mix");
        if (workflow === "rhythm") {
            assembly.setTrackValue(2, "gainCentibels", -400);
            check(shell.flushDrafts() && assembly.tracks[2].gainCentibels === -400, "save local cue fader");
        }
        evidence.track_count = assembly.tracks.length;
        independentEditor.saveProject(directory + workflow + ".wave");
        stage = 4;
    }
    function exerciseReturn() {
        if (stage === 0) {
            check(assembly.hasDocument, "the original project did not reopen");
            if (workflow === "rhythm-mixer" || workflow === "rhythm-edited-update") {
                if (workflow === "rhythm-mixer") {
                    assembly.setTrackValue(0, "gainCentibels", -420);
                } else {
                    assembly.selectClip(2, assembly.tracks[2].clips[0].id);
                    assembly.setClipTiming("timelineStartMillis", 3000);
                    assembly.setClipTiming("sourceEndMillis", 15500);
                    assembly.setClipValue("fadeInMillis", 170);
                }
                check(shell.flushDrafts(), "save a Wave timeline edit before reviewing returned stems");
                soundAssemblyController.exportAssembly(assembly.document, directory + workflow + "-baseline.wav");
                stage = 7;
                return;
            }
            beginReview();
        } else if (stage === 7 && !soundAssemblyController.running) {
            check(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            beginReview();
        } else if (stage === 8 && !rhythm.reviewing) {
            check(rhythm.review && rhythm.review.replaces_cue === update && !rhythm.superseded,
                rhythm.notice || "wrong cue update mode");
            if (workflow === "rhythm-standalone")
                evidence.standalone_range = [rhythm.review.start_ms, rhythm.review.end_ms];
            if (workflow === "rhythm-edited-update") {
                check(rhythm.review.end_ms === 18500 && rhythm.review.document.tracks[2].clips[0].timelineStartMillis === 3000,
                    "cue review did not follow the edited Wave placement");
                evidence.review_range = [rhythm.review.start_ms, rhythm.review.end_ms];
            }
            if (workflow === "rhythm-mixer") {
                check(rhythm.selected.mix_changed && rhythm.review.document.tracks[0].gainCentibels === -420,
                    "a mixer-only change lost the pending cue");
                evidence.fader_centibels = -420;
            }
            audition("original");
            stage = 1;
        } else if (stage === 1 && isAudible("original", (evidence.start_at_ms || 0) + 650)) {
            evidence.a_first_sample_ms = materialPlayer.firstDeviceReadWallMillis() - auditionAt;
            evidence.a_to_b_ms = isVoice ? vox.auditionMillis : rhythm.auditionMillis;
            materialPlayer.armAuditionContinuityCheck();
            switchAudition("candidate");
            stage = 3;
        } else if (stage === 3 && isAudible("candidate", switchPosition + 120)) {
            evidence.b_first_sample_ms = materialPlayer.firstDeviceReadWallMillis() - auditionAt;
            evidence.b_to_a_ms = isVoice ? vox.auditionMillis : rhythm.auditionMillis;
            switchAudition("original");
            stage = 6;
        } else if (stage === 6 && isAudible("original", switchPosition + 120)) {
            evidence.a_again_first_sample_ms = materialPlayer.firstDeviceReadWallMillis() - auditionAt;
            evidence.switches_kept_position = true;
            checkContinuity(2);
            undoBeforeAdoption = assembly.undoStack.length;
            const result = isVoice ? vox.applyReviewed() : rhythm.adopt();
            check(!!result, isVoice ? vox.errorText : rhythm.notice);
            if (isVoice) finishReturn();
            else stage = 9;
        } else if (stage === 9 && !rhythm.applying) {
            check(!rhythm.notice, rhythm.notice);
            finishReturn();
        } else if (stage === 4) {
            check(!independentEditor.errorText, independentEditor.errorText);
            evidence.project = independentEditor.projectPath;
            finish();
        }
    }
    function exportReopened() {
        if (stage === 0) {
            check(assembly.hasDocument, "saved project did not reopen");
            evidence.track_count = assembly.tracks.length;
            const name = workflow.slice("export-".length);
            const destination = directory + name + ".wav";
            if (name.startsWith("long-head-"))
                soundAssemblyController.exportAssembly(assembly.document, destination, 0, 3000);
            else if (name.startsWith("long-tail-"))
                soundAssemblyController.exportAssembly(assembly.document, destination,
                    assembly.durationMillis - 3000, assembly.durationMillis);
            else
                soundAssemblyController.exportAssembly(assembly.document, destination);
            stage = 1;
        } else if (stage === 1 && !soundAssemblyController.running) {
            check(soundAssemblyController.hasResult, soundAssemblyController.errorText);
            evidence.export = soundAssemblyController.outputPath;
            finish();
        }
    }
    function inspectReturnStatus() {
        check(rhythm.present(), rhythm.notice);
        check(rhythm.selected && rhythm.selected.status === "applied" && !rhythm.canReviewReturn,
            "a previously adopted Rhythm version still appears ready for review");
        evidence.status = rhythm.selected.status;
        evidence.review_available = rhythm.canReviewReturn;
        finish();
    }
    function itemNamed(item, name) {
        if (item.objectName === name) return item;
        for (const child of item.children) {
            const found = itemNamed(child, name);
            if (found) return found;
        }
        return null;
    }
    function checkContinuity(switches) {
        const continuity = materialPlayer.finishAuditionContinuityCheck();
        evidence.device_continuity = continuity;
        check(continuity.switches >= switches, "the device did not perform the expected mix switches");
        check(continuity.missing_frames === 0, "the audio callback padded a gap in the A/B audition");
        check(continuity.max_frame_delta === 0, "the A/B handoff changed the device frame position");
    }
    function exerciseTransfer() {
        if (stage === 0) {
            check(assembly.hasDocument && rhythm.present(), rhythm.notice || "transfer fixture unavailable");
            expectedTracks = assembly.tracks.length;
            if (transferRoundtrip) {
                before = assembly.copyAssembly(assembly.document);
                const lanes = itemNamed(assembly, "assemblyTimelineTracks");
                check(lanes && lanes.count === expectedTracks, "the interview lanes did not load");
                interviewLanes = Array.from({length: lanes.count}, (_, index) => lanes.itemAt(index));
                check(interviewLanes.every(lane => !!lane), "an interview lane is missing");
            }
            stage = 10;
        } else if (stage === 10) {
            longestPulseGap = 0;
            transferAt = Date.now();
            lastPulse = transferAt;
            const start = waveDialogueFixture.rhythmStart ?? (transferRoundtrip ? 420000 : 0);
            if (start > 0) assembly.seekTo(start);
            check(rhythm.reviewTake("", waveDialogueFixture.rhythmManifest, start), rhythm.notice);
            evidence.review_call_ms = Date.now() - transferAt;
            stage = 11;
        } else if (stage === 11 && workflow === "rhythm-transfer-cancel"
            && Date.now() - transferAt >= 100) {
            check(rhythm.reviewing, "benchmark review ended before cancellation");
            rhythmCue.cancelReview();
            evidence.cancel_requested_ms = Date.now() - transferAt;
            stage = 14;
        } else if (stage === 11 && rhythm.review) {
            const completed = Date.now();
            evidence.review_main_gap_ms = Math.max(longestPulseGap, completed - lastPulse);
            evidence.review_complete_ms = completed - transferAt;
            evidence.review_range = [rhythm.review.start_ms, rhythm.review.end_ms];
            expectedTracks += rhythm.review.manifest.tracks.length;
            if (transferRoundtrip) {
                check(rhythm.review.start_ms > 0 && rhythm.review.end_ms < assembly.durationMillis,
                    "the cue must leave unaffected audio on both sides");
                audition("original");
                stage = 17;
            } else {
                stage = 12;
            }
        } else if (stage === 17 && isAudible("original", 280)) {
            evidence.a_first_sample_ms = materialPlayer.firstDeviceReadWallMillis() - auditionAt;
            materialPlayer.armAuditionContinuityCheck();
            switchAudition("candidate");
            check(rhythm.playingRole === "original" && materialPlayer.active,
                "requesting B stopped A before the handoff");
            stage = 18;
        } else if (stage === 18 && isAudible("candidate", switchPosition + 120)) {
            evidence.b_first_sample_ms = materialPlayer.firstDeviceReadWallMillis() - auditionAt;
            switchAudition("original");
            stage = 19;
        } else if (stage === 19 && isAudible("original", switchPosition + 120)) {
            evidence.a_again_first_sample_ms = materialPlayer.firstDeviceReadWallMillis() - auditionAt;
            evidence.switches_kept_position = true;
            audition("candidate");
            audition("original");
            check(materialPlayer.active, "cancelling a pending switch stopped the device stream");
            stage = 21;
        } else if (stage === 21 && rhythm.playingRole === "original" && !rhythm.pendingRole
            && materialPlayer.active && Date.now() - auditionAt >= 150) {
            evidence.rapid_switch_cancelled = true;
            switchAudition("candidate");
            stage = 22;
        } else if (stage === 22 && isAudible("candidate", switchPosition + 120)) {
            evidence.warm_b_first_sample_ms = materialPlayer.firstDeviceReadWallMillis() - auditionAt;
            switchAudition("original");
            stage = 23;
        } else if (stage === 23 && isAudible("original", switchPosition + 120)) {
            checkContinuity(4);
            stage = 12;
        } else if (stage === 12) {
            longestPulseGap = 0;
            transferAt = Date.now();
            lastPulse = transferAt;
            undoBeforeAdoption = assembly.undoStack.length;
            check(rhythm.adopt(), rhythm.notice || "transfer adoption unavailable");
            evidence.adopt_call_ms = Date.now() - transferAt;
            stage = 13;
        } else if (stage === 13 && assembly.tracks.length === expectedTracks) {
            const completed = Date.now();
            evidence.adopt_complete_ms = completed - transferAt;
            // The completion check can run before the heartbeat after a stall.
            evidence.adopt_main_gap_ms = Math.max(longestPulseGap, completed - lastPulse);
            evidence.track_count = expectedTracks;
            if (transferRoundtrip) {
                stage = 20;
            } else if (workflow === "rhythm-transfer-portable") {
                independentEditor.saveProject(directory + workflow + ".wave");
                stage = 15;
            } else {
                finish();
            }
        } else if (stage === 20) {
            const lanes = itemNamed(assembly, "assemblyTimelineTracks");
            check(lanes && lanes.count === expectedTracks && interviewLanes.every((lane, index) => lane === lanes.itemAt(index)),
                "adoption rebuilt the existing interview lanes");
            evidence.retained_lanes = interviewLanes.length;
            check(assembly.undoStack.length === undoBeforeAdoption + 1, "the full cue needs exactly one undo step");
            check(JSON.stringify(assembly.tracks.slice(0, before.tracks.length)) === JSON.stringify(before.tracks),
                "adoption changed the original interview tracks");
            const sourceRail = itemNamed(assembly, "assemblySourceBrowser");
            const wasVisible = assembly.sourcesVisible;
            assembly.sourcesVisible = true;
            check(sourceRail && assembly.tracks.slice(before.tracks.length).every(track =>
                sourceRail.assets.some(asset => asset.id === track.clips[0].assetId)),
                "the sources panel did not show the adopted stems");
            assembly.sourcesVisible = wasVisible;
            const applied = snapshot();
            assembly.undo();
            check(snapshot() === assembly.authoredJson(before), "one undo did not restore the full interview");
            assembly.redo();
            check(snapshot() === applied && shell.flushDrafts(), "redo did not restore the adopted cue");
            evidence.undo_redo = true;
            independentEditor.saveProject(directory + workflow + ".wave");
            stage = 15;
        } else if (stage === 14 && !rhythm.reviewing) {
            check(!rhythm.review && !rhythm.selection && assembly.tracks.length === expectedTracks,
                "cancelled review published a candidate or changed the timeline");
            const completed = Date.now();
            evidence.cancel_complete_ms = completed - transferAt;
            evidence.cancel_main_gap_ms = Math.max(longestPulseGap, completed - lastPulse);
            evidence.cancelled = true;
            finish();
        } else if (stage === 15) {
            check(!independentEditor.errorText, independentEditor.errorText);
            evidence.project = independentEditor.projectPath;
            finish();
        }
    }
    function exerciseLongReference() {
        if (stage === 0) {
            const duration = assembly.durationMillis;
            check(assembly.hasDocument && duration >= 44 * 60 * 1000 && assembly.tracks.length === 12
                && assembly.totalClipCount() >= 300, "the long interview fixture did not reopen");
            evidence.duration_ms = duration;
            evidence.tracks = assembly.tracks.length;
            evidence.clips = assembly.totalClipCount();
            before = snapshot();
            check(rhythm.present("Original short score.", "project", null) && !rhythm.guideAvailable,
                "Rhythm proposed an unusable reference for the full long project");
            rhythm.close();
            check(vox.present("Welcome to the studio.", "project"), vox.errorText);
            const target = vox.placement();
            check(target && target.start_ms === 0 && target.end_ms === duration, "Vox guide range");
            const result = vox.createRequestForCurrent(target, "Welcome to the studio.", "", false, true);
            check(result && waveCollaborationGuide.running && vox.renderingGuideFor, "reference render did not start");
            evidence.request = result.request_path;
            evidence.request_hash = result.request_hash;
            stage = 1;
        } else if (stage === 1) {
            check(waveCollaborationGuide.running && vox.renderingGuideFor, "long reference finished before the cancellation check");
            if (waveCollaborationGuide.progress < 0.62) return;
            evidence.cancel_progress = waveCollaborationGuide.progress;
            const cancelAt = Date.now();
            vox.cancelTimingMix();
            evidence.cancel_ms = Date.now() - cancelAt;
            check(!waveCollaborationGuide.running && !vox.renderingGuideFor && snapshot() === before, "guide cancellation altered the timeline or left playback busy");
            vox.refreshTasks(false);
            check(vox.selectedTask && vox.selectedTask.status === "waiting", "cancelled guide lost the request");
            vox.close();
            independentEditor.saveProject(directory + "long-original.wave");
            stage = 4;
        } else if (stage === 4) {
            check(!independentEditor.errorText, independentEditor.errorText);
            evidence.project = independentEditor.projectPath;
            finish();
        }
    }
    function exerciseAssistant() {
        if (stage === 0) {
            check(assembly.hasDocument, "assistant fixture project did not reopen");
            before = snapshot();
            shell.assistantVisible = true;
            assembly.selectTimeRange(2000, 18000);
            waveAssistant.loadModels("codex");
            stage = 1;
        } else if (stage === 1 && !waveAssistant.busy) {
            const catalog = waveAssistant.models.codex;
            check(catalog && catalog.models.length, waveAssistant.modelErrors.codex || "missing Codex model catalog");
            const model = catalog.models.find(row => row.isDefault) || catalog.models[0];
            waveAssistant.selectModel("codex", model.model, model.defaultReasoningEffort || "");
            evidence.model = model.model;
            waveAssistant.send("I want to compose an original two-track instrumental score in Rhythm for the selected span, with soft keys and bass. Prepare the Wave handoff to Rhythm for my review.",
                shell.assistantContext("selection", false));
            stage = 2;
        } else if ((stage === 2 || stage === 4) && !waveAssistant.busy) {
            const entry = waveAssistant.exchanges[waveAssistant.exchanges.length - 1];
            const action = stage === 2 ? "rhythm_cue" : "vox_dubbing";
            check(entry && entry.status === "completed" && entry.turn_id, entry ? entry.error : "no Codex turn");
            check(entry.proposal && entry.proposal.action === action && !entry.resolution, "unexpected assistant proposal for " + action);
            check(!rhythm.visible && !vox.visible && snapshot() === before, "assistant changed the project before confirmation");
            check(shell.applyAssistantProposal(entry.id, entry.proposal), "assistant proposal did not open the native handoff");
            evidence[action] = {turn_id: entry.turn_id, scope: entry.proposal.scope};
            if (stage === 2) {
                check(rhythm.visible && rhythm.startValue === 2000 && rhythm.endValue === 18000, "assistant Rhythm range changed");
                stage = 3;
            } else {
                check(vox.visible && vox.actionMode === "overlay" && vox.startValue === 0
                    && vox.endValue === assembly.durationMillis, "assistant Vox full-program placement changed");
                finish();
            }
        } else if (stage === 3) {
            rhythm.close();
            waveAssistant.send("Instead, prepare a Vox dubbing request covering the full programme from the beginning on a new voice track. Use this original script: Welcome to the studio. Today we will check the whole mix.",
                shell.assistantContext("project", false));
            stage = 4;
        }
    }
    Timer {
        interval: 20; repeat: true
        running: !!smoke.fixtureRoot && smoke.workflow.startsWith("rhythm-transfer")
            && smoke.stage >= 10 && !smoke.reportJson
        onTriggered: {
            const now = Date.now();
            if (smoke.lastPulse)
                smoke.longestPulseGap = Math.max(smoke.longestPulseGap, now - smoke.lastPulse);
            smoke.lastPulse = now;
        }
    }
    Timer {
        interval: 150; repeat: true
        running: !!smoke.fixtureRoot && !smoke.reportJson
        onTriggered: {
            try {
                if (++smoke.ticks > 600) throw new Error("collaboration stage timed out at " + smoke.stage
                    + " · " + rhythm.notice + " · " + vox.errorText + " · " + materialPlayer.errorText);
                if ((smoke.stage === 1 || smoke.stage === 3 || smoke.stage === 6) && smoke.workflow !== "prepare"
                    && smoke.workflow !== "assistant" && !smoke.workflow.startsWith("export-")
                    && !waveProposalMix.running && waveProposalMix.errorText)
                    throw new Error(waveProposalMix.errorText);
                if (!shell.ready || independentEditor.busy) return;
                if (smoke.workflow === "prepare") smoke.prepare();
                else if (smoke.workflow === "assistant") smoke.exerciseAssistant();
                else if (smoke.workflow === "rhythm-status") smoke.inspectReturnStatus();
                else if (smoke.workflow.startsWith("rhythm-transfer")) smoke.exerciseTransfer();
                else if (smoke.workflow === "long-reference") smoke.exerciseLongReference();
                else if (smoke.workflow.startsWith("export-")) smoke.exportReopened();
                else smoke.exerciseReturn();
            } catch (failure) {
                smoke.reportJson = JSON.stringify({ok:false, error:String(failure), stage:smoke.stage, evidence:smoke.evidence});
            }
        }
    }
}
