//! Native rehearsal of dense arrangement editing and the delivery dialog.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property var singleEditor
    required property string fixtureRoot
    required property string phase
    readonly property bool denseRoundTrip: phase === "delivery-dense-roundtrip"
    readonly property bool denseExport: phase === "delivery-dense-export"
    readonly property bool interviewViewport: phase.startsWith("delivery-interview-viewport")
    readonly property var interviewRange: ({start: 1356000, end: 1362000})
    readonly property bool reopening: phase === "delivery-reopen" || denseRoundTrip
    readonly property bool longInterview: phase === "delivery-long"
    readonly property bool batchValidation: phase.startsWith("delivery-batch-")
    readonly property bool cancelValidation: phase.startsWith("delivery-export-cancel-")
    readonly property bool transportDuringDelivery: phase.startsWith("delivery-export-transport")
    readonly property bool editingDuringDelivery: phase.startsWith("delivery-edit-")
    readonly property var delivery: assembly.deliveryDialog.exporter
    readonly property bool singleValidation: phase.startsWith("delivery-single-")
    property var batchSources: []
    readonly property var outputs: longInterview ? [
        {key: "package", path: "cancelled", mode: "package", format: "wav_pcm24", cancel: true},
        {key: "package", path: "delivery", mode: "package", format: "wav_pcm24"}
    ] : denseRoundTrip || denseExport ? [
        {key: "master", path: "Dense master.wav", mode: "mix", format: "wav_pcm24"}
    ] : interviewViewport ? [
        {key: "master", path: "Interview section.wav", mode: "mix", format: "wav_pcm24"}
    ] : [
        {key: "master", path: "Reference master.wav", mode: "mix", format: "wav_pcm24"},
        {key: "archive", path: "Archive.flac", mode: "mix", format: "flac24"},
        {key: "review", path: "Review.m4a", mode: "mix", format: "aac_m4a"},
        {key: "package", path: "cancelled", mode: "package", format: "wav_pcm24", cancel: true},
        {key: "package", path: "delivery", mode: "package", format: "wav_pcm24"}
    ]
    readonly property var range: interviewViewport ? interviewRange
        : longInterview || denseRoundTrip || denseExport ? null : ({start: 350, end: 2950})
    property var originalTracks: []
    property var timeline: null
    property string movedId: ""
    property real positionBeforeMove: 0
    property int deliveryIndex: 0
    property int ticks: 0
    property int stage: 0
    property string reportJson: ""
    property var facts: ({})
    property var viewport: null
    property var draggedClip: null
    property var frameTimes: []
    property real previousFrame: 0
    property real sampleWall: 0
    property real samplePosition: 0
    property real deliveryStarted: 0
    property int gestures: 0
    property real releaseStarted: 0
    property real releasePosition: 0
    property bool releaseDeviceArmed: false
    property var releaseDocumentTimes: []
    property int interviewTrack: -1
    property string interviewClip: ""
    property real interviewScroll: 0
    property real interviewZoom: 0
    property real tailStarted: 0
    onStageChanged: if (fixtureRoot.length) console.info("Production rehearsal stage " + stage)

    function require(condition, message) {
        if (!condition) throw new Error(message);
    }
    function url(name) { return "file://" + fixtureRoot + "/" + name; }
    function findItem(item, name) {
        const children = item.children || [];
        for (const child of children)
            if (child.objectName === name) return child;
        for (const child of children) {
            const found = findItem(child, name);
            if (found) return found;
        }
        return null;
    }
    function sampleFrames() {
        frameTimes = [];
        previousFrame = 0;
        sampleWall = Date.now();
        samplePosition = player.position;
    }
    function frameResult() {
        const times = frameTimes.slice().sort((a, b) => a - b);
        const elapsed = Date.now() - sampleWall;
        const rendered = player.position - samplePosition;
        const sample = {samples: times.length, p95_ms: times[Math.ceil(times.length * 0.95) - 1] || 0,
            max_ms: times[times.length - 1] || 0, wall_ms: elapsed, transport_ms: rendered};
        if (times.length < 5 || rendered <= elapsed * 0.75 || !player.playing) {
            facts.failedFrameSample = Object.assign({playing: player.playing}, sample);
            throw new Error("playback failed to keep advancing while the timeline was active");
        }
        return sample;
    }
    function finish() { reportJson = JSON.stringify({ok: true, facts: facts}); }

    function playDeliveryCue(target: int): void {
        const play = findItem(assembly, "assemblyPreviewButton");
        require(play?.enabled, "the Preview button is disabled during delivery");
        assembly.seekTo(target);
        samplePosition = target;
        player.armFirstDeviceReadTiming(target * 48);
        player.armAuditionContinuityCheck(target * 48);
        sampleWall = Date.now();
        play.clicked();
    }

    function deliveryTransportStep(): void {
        const render = delivery;
        const idle = phase.endsWith("-idle");
        const cancel = phase.endsWith("-cancel");
        require(!render.errorText && !player.errorText, render.errorText || player.errorText);
        switch (stage) {
        case 0: {
            if (!shell.ready || independentEditor.busy) return;
            shell.showMultitrack();
            require(assembly.totalClipCount() === 344 && assembly.durationMillis === 2700000 && !player.active,
                "delivery transport needs a cold 45-minute interview");
            facts.playbacks = [];
            if (!idle) {
                require(shell.exportAudio(), "could not open the normal delivery dialog");
                const dialog = assembly.deliveryDialog;
                require(dialog.applyPreset("master"), "the WAV master preset is unavailable");
                dialog.destination = url("Concurrent master.wav");
                facts.revision = dialog.revision.revisionId;
                deliveryStarted = Date.now();
                require(dialog.requestExport() && render.exporting && shell.processing && shell.canSaveProject,
                    "full-length delivery did not start");
            }
            playDeliveryCue(2684000);
            stage = 200;
            return;
        }
        case 200:
        case 201: {
            require((idle || render.exporting) && Date.now() - sampleWall < 18000,
                "the device did not reach the requested cue during delivery");
            const first = player.firstDeviceReadWallMillis();
            if (!first || Date.now() - first < 550) return;
            require(player.playing && player.firstDeviceReadStartFrame() === samplePosition * 48
                && player.position > samplePosition, "playback reached the wrong cue");
            const device = player.finishAuditionContinuityCheck();
            require(device.missing_frames === 0, "the device ran out of frames during delivery");
            facts.playbacks.push({targetMillis: samplePosition, firstDeviceFrame: player.firstDeviceReadStartFrame(),
                firstDeviceMillis: first - sampleWall, device});
            if (stage === 200) {
                const stop = findItem(assembly, "stopAssemblyTransport");
                require(stop?.enabled, "the timeline Stop control is unavailable");
                const before = Date.now();
                stop.clicked();
                facts.stopMillis = Date.now() - before;
                require(!player.active && (idle || render.exporting),
                    "stopping playback cancelled delivery");
                playDeliveryCue(12000);
                stage = 201;
                return;
            }
            if (idle) {
                finish();
                return;
            }
            samplePosition = player.position;
            player.armAuditionContinuityCheck();
            if (cancel) requestDeliveryCancel();
            stage = 202;
            return;
        }
        case 202:
            require(player.playing && player.position >= samplePosition, "delivery interrupted playback");
            if (render.running || player.position < samplePosition + 150) return;
            facts.finish = player.finishAuditionContinuityCheck();
            require(facts.finish.missing_frames === 0 && assembly.document.revisionId === facts.revision,
                "delivery changed playback or project revision");
            require(cancel ? render.exportCancelled && !render.hasResult : render.hasResult,
                "delivery reported the wrong outcome");
            facts.exportMillis = Date.now() - deliveryStarted;
            facts.exportCancelled = render.exportCancelled;
            facts.output = render.outputPath;
            facts.previewReusedSources = soundAssemblyController.reusedSourceCount;
            facts.deliveryReusedSources = render.reusedSourceCount;
            finish();
            return;
        }
    }

    function deliveryEditStep(): void {
        const editOnly = phase.endsWith("-idle");
        const reopen = phase.endsWith("-reopen");
        const cancel = phase.endsWith("-cancel");
        const backgroundDelivery = !editOnly && !reopen;
        const auditionCue = 1351200;
        require(!delivery.errorText && !player.errorText, delivery.errorText || player.errorText);
        switch (stage) {
        case 0: {
            if (!shell.ready || independentEditor.busy) return;
            shell.showMultitrack();
            require(assembly.totalClipCount() === 344 && assembly.durationMillis === 2700000,
                "the delivery edit needs the long interview fixture");
            const track = assembly.tracks.findIndex(item => item.name === "02 Guest");
            const start = reopen ? 1349300 : 1350000;
            const clip = assembly.tracks[track]?.clips.find(item => item.timelineStartMillis === start);
            require(clip, "the saved or original guest clip is missing");
            facts.clipId = clip.id;
            facts.clipStart = clip.timelineStartMillis;
            if (reopen) {
                facts.savedRevision = assembly.document.revisionId;
                playDeliveryCue(auditionCue);
                stage = 211;
                return;
            }
            if (backgroundDelivery) {
                require(shell.exportAudio(), "could not open the normal delivery dialog");
                const dialog = assembly.deliveryDialog;
                dialog.applyPreset("master");
                dialog.destination = url("Pinned mix.wav");
                facts.pinnedRevision = dialog.revision.revisionId;
                facts.pinnedRevisionNumber = dialog.revision.revisionNumber;
                deliveryStarted = Date.now();
                require(dialog.requestExport() && delivery.exporting && !shell.editingBusy,
                    "background delivery blocked editing");
                require(!findItem(shell.header, "openProjectButton").enabled
                    && !findItem(shell.header, "closeProjectButton").enabled
                    && !findItem(shell.header, "exportAudioButton").enabled,
                    "an in-flight delivery lost its project lifetime or destination guard");
            }
            assembly.selectClip(track, clip.id);
            const started = Date.now();
            assembly.moveClip(track, clip.id, start - 700);
            facts.moveMillis = Date.now() - started;
            require(assembly.clipById(clip.id).timelineStartMillis === start - 700, "clip move did not apply");
            const undo = findItem(shell.header, "undoProjectButton");
            const redo = findItem(shell.header, "redoProjectButton");
            require(undo?.enabled, "Undo is unavailable during delivery");
            undo.clicked();
            require(assembly.clipById(clip.id).timelineStartMillis === start && redo?.enabled,
                "Undo did not restore the original edit");
            redo.clicked();
            require(assembly.clipById(clip.id).timelineStartMillis === start - 700, "Redo did not restore the edit");
            const save = findItem(shell.header, "saveProjectButton");
            require(save?.enabled && (!backgroundDelivery || delivery.exporting), "Save is unavailable during delivery");
            sampleWall = Date.now();
            save.clicked();
            require(independentEditor.busy, "the Save control did not start a portable write");
            stage = 210;
            return;
        }
        case 210:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText && !assembly.dirty && !shell.projectDirty,
                independentEditor.errorText || "the edited project did not save");
            facts.saveMillis = Date.now() - sampleWall;
            facts.savedRevision = assembly.document.revisionId;
            facts.clipStart = assembly.clipById(facts.clipId).timelineStartMillis;
            if (backgroundDelivery) {
                require(delivery.exporting && facts.savedRevision > facts.pinnedRevision
                    && assembly.deliveryDialog.revision.revisionId === facts.pinnedRevision,
                    "saving a later revision changed or stopped the queued delivery");
                const status = findItem(assembly, "assemblyOperationStatus");
                require(status?.visible && status.text.includes(String(facts.pinnedRevisionNumber)),
                    "delivery lost its pinned revision label");
            }
            playDeliveryCue(auditionCue);
            stage = 211;
            return;
        case 211: {
            require(Date.now() - sampleWall < 18000
                && (!backgroundDelivery || delivery.exporting), "the edited cue did not play while delivery was active");
            const first = player.firstDeviceReadWallMillis();
            if (!first || Date.now() - first < 550) return;
            facts.firstDeviceMillis = first - sampleWall;
            facts.firstDeviceFrame = player.firstDeviceReadStartFrame();
            facts.device = player.finishAuditionContinuityCheck();
            require(player.playing && player.position > samplePosition && facts.firstDeviceFrame === samplePosition * 48
                && facts.device.missing_frames === 0, "playback lost the saved edit's cue");
            if (!backgroundDelivery) {
                finish();
                return;
            }
            samplePosition = player.position;
            player.armAuditionContinuityCheck();
            if (cancel) requestDeliveryCancel();
            stage = 212;
            return;
        }
        case 212:
            require(player.playing && player.position >= samplePosition, "delivery interrupted the edited playback");
            if (delivery.running || player.position < samplePosition + 150) return;
            facts.deliveryMillis = Date.now() - deliveryStarted;
            facts.deliveryCancelled = delivery.exportCancelled;
            facts.afterPlayback = player.finishAuditionContinuityCheck();
            require((cancel ? delivery.exportCancelled && !delivery.hasResult : delivery.hasResult)
                && facts.afterPlayback.missing_frames === 0 && assembly.document.revisionId === facts.savedRevision,
                "delivery changed the saved revision or its playback");
            finish();
            return;
        }
    }

    function batchStep() {
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy) return;
            require(assembly.totalClipCount() === 344 && assembly.durationMillis === 2700000,
                "synthetic interview project is missing");
            if (phase === "delivery-batch-other") {
                require(!batchExporter.recoverable && !batchExporter.running, "another project inherited the batch queue");
                facts.isolatedQueue = true;
                finish();
                return;
            }
            if (phase.startsWith("delivery-batch-resume")) {
                require(batchExporter.recoverable, "the previous batch cannot be resumed");
                facts.beforeResume = {completed: batchExporter.completedCount, failed: batchExporter.failedCount};
                if (phase.endsWith("edit")) {
                    const index = shell.assets.findIndex(asset => asset.path.endsWith("/Queued source.wav"));
                    require(index >= 0, "the original queued source is missing");
                    shell.chooseSource(index);
                    stage = 101;
                    return;
                }
                batchExporter.resume();
                require(batchExporter.running, "could not resume the batch");
                stage = 100;
                return;
            }
            batchSources = shell.assets.filter(asset => asset.path.endsWith("/Queued source.wav")
                || asset.path.endsWith("/Following source.wav"));
            if (batchSources.length !== 2) {
                independentEditor.importAudio([url("Queued source.wav"), url("Following source.wav")]);
                stage = 99;
                return;
            }
            startBatch();
            return;
        case 99:
            if (independentEditor.busy || shell.assets.length < 14) return;
            batchSources = shell.assets.filter(asset => asset.path.endsWith("/Queued source.wav")
                || asset.path.endsWith("/Following source.wav"));
            require(batchSources.length === 2, "could not admit the two synthetic sources");
            startBatch();
            return;
        case 100:
            if (phase === "delivery-batch-cancel" && !facts.cancel && batchExporter.running
                    && batchExporter.completedCount === 1 && batchExporter.currentName.includes("Queued source")) {
                const start = Date.now();
                batchExporter.cancel();
                facts.cancel = {requestMs: Date.now() - start, waitingForAcknowledgement: batchExporter.running};
            }
            if (batchExporter.running) return;
            facts.batch = {completed: batchExporter.completedCount, failed: batchExporter.failedCount,
                recoverable: batchExporter.recoverable, result: batchExporter.hasResult,
                error: batchExporter.errorText};
            finish();
            return;
        case 101:
            singleEditor.adjustment.setGain(-1500);
            require(singleEditor.dirty, "the independent source edit did not reach the waveform editor");
            singleEditor.save();
            require(!singleEditor.dirty && singleEditor.adjustment.gainCentibels === -1500,
                "the independent source edit could not be saved before retrying");
            facts.editedSourceBeforeRetry = true;
            batchExporter.resume();
            require(batchExporter.running, "could not resume the original batch snapshot");
            stage = 100;
            return;
        }
    }

    function startBatch() {
        const first = phase === "delivery-batch-cancel" ? "Queued source" : "Following source";
        batchSources = batchSources.slice().sort((a, b) => Number(a.path.includes(first)) - Number(b.path.includes(first)));
        batchExporter.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        batchExporter.start(batchSources, url("batch"), "wav_pcm24");
        require(batchExporter.running, batchExporter.errorText || "the batch did not start");
        stage = 100;
    }
    function requestDeliveryCancel() {
        const control = findItem(assembly, "cancelAssemblyDelivery");
        require(control?.enabled, "the export has no active cancel control");
        const started = Date.now();
        control.clicked();
        facts.cancel = {requestMs: Date.now() - started, waitingForAcknowledgement: delivery.running};
    }

    Connections {
        target: smoke.delivery
        function onProgressChanged() {
            const threshold = smoke.phase.endsWith("late") ? 1 : 0.25;
            if (smoke.cancelValidation && smoke.stage === 111 && !smoke.facts.cancel
                    && smoke.delivery.running && smoke.delivery.progress >= threshold) {
                try { smoke.requestDeliveryCancel(); }
                catch (error) { smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts}); }
            }
        }
    }

    function exportCancellationStep() {
        const render = delivery;
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy) return;
            require(assembly.totalClipCount() === 344 && assembly.durationMillis === 2700000,
                "the delivery cancellation requires the long synthetic interview");
            assembly.seekTo(interviewRange.start);
            assembly.preview();
            stage = 110;
            return;
        case 110: {
            if (soundAssemblyController.errorText) throw new Error(soundAssemblyController.errorText);
            if (!player.playing || soundAssemblyController.running) return;
            player.armAuditionContinuityCheck();
            samplePosition = player.position;
            require(assembly.exportMix(interviewRange), "could not open the Wave export dialog");
            const dialog = assembly.deliveryDialog;
            dialog.applyPreset("package");
            dialog.destination = url("delivery");
            facts.revision = dialog.revision.revisionId;
            require(dialog.requestExport() && render.running && player.playing, "export stopped the active device");
            const before = assembly.tracks[0].gainCentibels;
            assembly.setTrackValue(0, "gainCentibels", before - 250);
            require(assembly.tracks[0].gainCentibels === before - 250 && shell.processing,
                "an in-flight timeline delivery blocked a mix edit");
            assembly.undo();
            require(assembly.tracks[0].gainCentibels === before && player.playing && render.exporting,
                "undoing a mix edit stopped playback or delivery");
            facts.editAndUndoDuringDelivery = true;
            stage = 111;
            return;
        }
        case 111:
            if (!facts.cancel && render.running && phase.endsWith("mid") && render.progress >= 0.25)
                requestDeliveryCancel();
            if (render.running) return;
            require(!render.errorText, render.errorText);
            facts.published = render.hasResult;
            facts.output = render.outputPath;
            if (phase.endsWith("mid") && render.exportCancelled) {
                require(facts.cancel && !facts.published && assembly.exportMix(interviewRange), "could not retry the cancelled delivery");
                const dialog = assembly.deliveryDialog;
                dialog.applyPreset("package");
                dialog.destination = url("retry");
                require(dialog.revision.revisionId === facts.revision && dialog.requestExport() && render.running,
                    "retry did not start from the original assembly revision");
                stage = 112;
                return;
            }
            facts.playback = player.finishAuditionContinuityCheck();
            require(player.playing && player.position >= samplePosition && facts.playback.missing_frames === 0,
                "background export or cancellation interrupted playback");
            finish();
            return;
        case 112:
            if (render.running) return;
            require(render.hasResult, render.errorText || "retry could not publish the complete delivery");
            facts.retryOutput = render.outputPath;
            facts.playback = player.finishAuditionContinuityCheck();
            require(player.playing && player.position >= samplePosition && facts.playback.missing_frames === 0,
                "cancelling and retrying the background export interrupted playback");
            finish();
            return;
        }
    }
    function singleDeliveryStep() {
        const profile = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        const source = shell.assets.findIndex(asset => asset.path.endsWith("/Queued source.wav"));
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy) return;
            require(source < 0, "single-file test expects a fresh synthetic copy");
            independentEditor.importAudio([url("Queued source.wav")]);
            stage = 120;
            return;
        case 120:
            if (independentEditor.busy || source < 0) return;
            shell.chooseSource(source);
            stage = 121;
            return;
        case 121:
            require(shell.exportAudio(), "the native single-file export dialog did not open");
            singleEditor.exportDialog.debugExport(url("Single.wav"), profile);
            require(renderExporter.running, renderExporter.errorText || "single-file render did not start");
            stage = 122;
            return;
        case 122:
            if (renderExporter.running) return;
            facts.single = {result: renderExporter.hasResult, path: renderExporter.outputPath, error: renderExporter.errorText};
            singleEditor.exportDialog.debugExport(url("Single retry.wav"), profile);
            require(renderExporter.running, renderExporter.errorText || "single-file retry did not start");
            stage = 123;
            return;
        case 123:
            if (renderExporter.running) return;
            require(renderExporter.hasResult, renderExporter.errorText);
            facts.retried = renderExporter.outputPath;
            finish();
            return;
        }
    }
    function step() {
        if (batchValidation) { batchStep(); return; }
        if (cancelValidation) { exportCancellationStep(); return; }
        if (transportDuringDelivery) { deliveryTransportStep(); return; }
        if (editingDuringDelivery) { deliveryEditStep(); return; }
        if (singleValidation) { singleDeliveryStep(); return; }
        const exporter = delivery;
        const preview = soundAssemblyController;
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy) return;
            shell.showMultitrack();
            require(assembly.hasDocument, "the production fixture did not open");
            if (interviewViewport) {
                facts.durationMillis = assembly.durationMillis;
                facts.tracks = assembly.tracks.length;
                facts.clips = assembly.totalClipCount();
                require(facts.durationMillis === 2700000 && facts.tracks === 12 && facts.clips === 344,
                    "the 45-minute interview fixture did not open");
                if (phase === "delivery-interview-viewport-reopen") {
                    assembly.selectTimeRange(interviewRange.start, interviewRange.end);
                    stage = 5;
                    return;
                }
                viewport = findItem(assembly, "assemblyTimeline");
                const contains = clip => clip.timelineStartMillis <= interviewRange.start
                    && clip.timelineStartMillis + clip.sourceEndMillis - clip.sourceStartMillis > interviewRange.start;
                interviewTrack = assembly.tracks.findIndex(track => track.clips.some(contains));
                require(viewport && interviewTrack >= 0, "an interview clip could not be located at the playhead");
                interviewClip = assembly.tracks[interviewTrack].clips.find(contains).id;
                assembly.seekTo(interviewRange.start);
                assembly.zoomBy(36 / assembly.pixelsPerSecond);
                viewport.contentX = Math.max(0, assembly.laneXAtTime(interviewRange.start) - 240);
                player.armFirstDeviceReadTiming();
                tailStarted = Date.now();
                assembly.preview();
                stage = 40;
                return;
            }
            if (longInterview) {
                facts.durationMillis = assembly.durationMillis;
                facts.tracks = assembly.tracks.length;
                facts.clips = assembly.totalClipCount();
                require(facts.durationMillis === 2700000 && facts.tracks === 12, "the long interview did not open");
                stage = 5;
                return;
            }
            if (denseRoundTrip || denseExport) facts.durationMillis = assembly.durationMillis;
            if (denseExport) {
                facts.denseClips = assembly.totalClipCount();
                require(facts.denseClips === 1024, "a saved dense project did not reopen");
                stage = 5;
                return;
            }
            timeline = findItem(assembly, "assemblyTimelineTracks");
            require(timeline, "the timeline lane repeater was not found");
            if (!reopening) {
                require(assembly.tracks.length === 2, "two source tracks are required");
                originalTracks = assembly.copyAssembly(assembly.document).tracks;
                assembly.mutate(next => {
                    const source = next.tracks[0].clips[0];
                    next.tracks = next.tracks.slice(0, 1);
                    next.tracks[0].clips = Array.from({length: assembly.clipLimit}, (_, index) => Object.assign({}, source, {
                        id: backend.newAssemblyObjectId(), sourceStartMillis: 0, sourceEndMillis: 500,
                        timelineStartMillis: index * 400, fadeInMillis: 100, fadeOutMillis: 100
                    }));
                });
                assembly.fitProject();
            }
            stage = 1;
            break;
        case 1: {
            const lane = timeline.itemAt(0);
            if (!lane || lane.track.clips.length !== assembly.clipLimit) return;
            facts.denseClips = assembly.totalClipCount();
            facts.crossfades = lane.crossfades.length;
            require(facts.denseClips === 1024 && facts.crossfades === 1023, "dense crossfades did not materialize");
            if (reopening) {
                viewport = findItem(assembly, "assemblyTimeline");
                const clip = lane.track.clips[100];
                movedId = clip.id;
                positionBeforeMove = clip.timelineStartMillis;
                assembly.seekTo(positionBeforeMove);
                assembly.zoomBy(90 / assembly.pixelsPerSecond);
                viewport.contentX = Math.max(0, assembly.laneXAtTime(positionBeforeMove) - 160);
                player.armFirstDeviceReadTiming();
                assembly.preview();
                stage = 20;
                return;
            }
            const clip = lane.track.clips[512];
            movedId = clip.id;
            positionBeforeMove = clip.timelineStartMillis;
            assembly.selectClip(0, movedId);
            assembly.moveClip(0, movedId, positionBeforeMove + 30);
            stage = 2;
            break;
        }
        case 2:
            require(assembly.clipById(movedId).timelineStartMillis === positionBeforeMove + 30
                && timeline.itemAt(0).crossfades.length === 1021, "moving a dense clip missed its overlay update");
            assembly.undo();
            stage = 3;
            break;
        case 3:
            require(assembly.clipById(movedId).timelineStartMillis === positionBeforeMove
                && timeline.itemAt(0).crossfades.length === 1023, "Undo did not restore the dense lane");
            require(shell.flushDrafts(), "the dense lane could not be saved");
            independentEditor.saveProject(url("Dense editing.wave"));
            stage = 4;
            break;
        case 4: {
            if (independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            facts.denseUndo = true;
            assembly.mutate(next => { next.name = "Interview delivery"; next.tracks = originalTracks; });
            const bus = assembly.addMixBus();
            require(bus, "a dialogue bus could not be added");
            assembly.setTrackOutput(0, bus);
            assembly.setBusValue(0, "gainCentibels", -450);
            stage = 5;
            break;
        }
        case 5: {
            if (deliveryIndex === outputs.length) { finish(); return; }
            const spec = outputs[deliveryIndex];
            require(assembly.exportMix(range), "the regular multitrack export dialog did not open");
            const dialog = assembly.deliveryDialog;
            require(dialog.visible && dialog.applyPreset(spec.key), "delivery preset is unavailable");
            require(dialog.exportSettings.format === spec.format && dialog.exportSettings.sampleRate === 48000
                && dialog.exportSettings.channels === 2 && dialog.outputMode === spec.mode, "the preset selected incorrect output settings");
            require(!facts.revision || facts.revision === dialog.revision.revisionId, "exports targeted differing revisions");
            facts.revision = dialog.revision.revisionId;
            if (spec.mode === "package") require(dialog.packageFileCount === (longInterview ? 16 : 5),
                "complete delivery preview counted the wrong files");
            dialog.destination = url(spec.path);
            require(dialog.requestExport() && exporter.running, exporter.errorText || "delivery did not start");
            deliveryStarted = Date.now();
            if (spec.cancel && !longInterview) exporter.cancel();
            stage = 6;
            break;
        }
        case 6: {
            const spec = outputs[deliveryIndex];
            if (exporter.running) {
                if (spec.cancel && longInterview && exporter.progress >= 0.28) {
                    facts.cancelledProgress = exporter.progress;
                    exporter.cancel();
                }
                return;
            }
            if (spec.cancel)
                require(!exporter.hasResult && (!longInterview || facts.cancelledProgress), "cancelled delivery was published");
            else {
                require(exporter.hasResult, exporter.errorText || "export failed");
                if (spec.mode === "package") {
                    facts.packagePath = exporter.outputPath;
                    facts.fileCount = exporter.stemCount;
                    facts.exportWallMillis = Date.now() - deliveryStarted;
                }
            }
            ++deliveryIndex;
            stage = 5;
            break;
        }
        case 20:
            require(!player.errorText && !preview.errorText, player.errorText || preview.errorText);
            if (!player.playing || !player.firstDeviceReadWallMillis() || !assembly.previewCurrent) return;
            sampleFrames();
            stage = 21;
            break;
        case 21:
            if (Date.now() - sampleWall < 1500) return;
            facts.idle = frameResult();
            gestures = 0;
            sampleFrames();
            stage = 22;
            break;
        case 22:
            if (++gestures <= 16) {
                viewport.contentX += gestures % 4 < 2 ? 64 : -64;
                assembly.zoomBy(gestures % 2 ? 1.15 : 1 / 1.15);
                return;
            }
            facts.panZoom = frameResult();
            viewport.contentX = Math.max(0, assembly.laneXAtTime(positionBeforeMove) - 160);
            stage = 19;
            break;
        case 19:
            draggedClip = findItem(timeline.itemAt(0), "assemblyClip_" + movedId);
            if (!draggedClip) return;
            draggedClip.begin("move");
            gestures = 0;
            sampleFrames();
            stage = 23;
            break;
        case 23:
            if (++gestures <= 12) {
                draggedClip.dragMove(3 * gestures, Qt.ShiftModifier);
                return;
            }
            facts.dragPreview = frameResult();
            require(draggedClip.draft.timelineStartMillis !== positionBeforeMove, "drag did not change the draft");
            releaseStarted = Date.now();
            releasePosition = player.position;
            draggedClip.finish();
            facts.commitCallMillis = Date.now() - releaseStarted;
            facts.playingAfterCommit = player.playing;
            facts.releaseTargetFrame = Math.round(assembly.previewStartMillis - assembly.previewRangeStart) * 48;
            facts.movedStartMillis = assembly.clipById(movedId).timelineStartMillis;
            require(facts.movedStartMillis !== positionBeforeMove, "drag was not applied");
            stage = 24;
            break;
        case 24:
            require(!player.errorText && !preview.errorText, player.errorText || preview.errorText);
            if (!releaseDeviceArmed || !player.firstDeviceReadWallMillis() || !player.playing
                || !assembly.previewCurrent || player.position < releasePosition + 80) return;
            facts.resumedAfterCommit = true;
            facts.observedResumeMillis = Date.now() - releaseStarted;
            facts.firstDeviceReadMillis = player.firstDeviceReadWallMillis() - releaseStarted;
            facts.releaseDeviceFrame = player.firstDeviceReadStartFrame();
            require(facts.releaseDeviceFrame === facts.releaseTargetFrame, "playback resumed at the wrong frame after the drop");
            facts.releaseDocumentTimes = releaseDocumentTimes.slice();
            if (denseRoundTrip) {
                facts.originalStartMillis = positionBeforeMove;
                facts.movedClipId = movedId;
                facts.movedCrossfades = timeline.itemAt(0).crossfades.length;
                require(facts.movedCrossfades !== facts.crossfades, "moving the clip did not update its crossfades");
                stage = 28;
                return;
            }
            assembly.undo();
            require(assembly.clipById(movedId).timelineStartMillis === positionBeforeMove, "drag did not undo");
            assembly.stopPlayback();
            assembly.selectClip(0, movedId);
            assembly.automationEditing = true;
            viewport.contentX = Math.max(0, assembly.laneXAtTime(positionBeforeMove) - 160);
            stage = 25;
            break;
        case 25: {
            draggedClip = findItem(timeline.itemAt(0), "assemblyClip_" + movedId);
            const handle = draggedClip && findItem(draggedClip, "gainEnvelopeHandle");
            require(handle && handle.enabled, "the visible clip could not edit its gain envelope");
            handle.parent.activePoint = 0;
            viewport.contentX = assembly.laneXAtTime(250000);
            stage = 26;
            break;
        }
        case 26: {
            const retained = findItem(timeline.itemAt(0), "assemblyClip_" + movedId);
            require(retained && retained === draggedClip && retained.visibleWidth === 0,
                "scrolling away unloaded the active gain envelope");
            findItem(retained, "gainEnvelopeHandle").parent.activePoint = -1;
            stage = 27;
            break;
        }
        case 27:
            require(!findItem(timeline.itemAt(0), "assemblyClip_" + movedId),
                "the offscreen clip was retained after its gain gesture ended");
            facts.gainEditorRetainedAcrossViewport = true;
            assembly.automationEditing = false;
            finish();
            break;
        case 28:
            require(player.playing && assembly.previewCurrent, "the recovery checkpoint interrupted the new mix");
            if (assembly.dirty || player.position < releasePosition + 1000) return;
            facts.playedThroughRecovery = true;
            facts.recoveredMillis = Date.now() - releaseStarted;
            assembly.stopPlayback();
            assembly.undo();
            require(assembly.clipById(movedId).timelineStartMillis === positionBeforeMove
                && timeline.itemAt(0).crossfades.length === 1023, "one undo did not restore the move and fades");
            require(shell.flushDrafts(), "undo could not be checkpointed");
            independentEditor.saveProject(url("Dense undo.wave"));
            stage = 29;
            break;
        case 29:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            assembly.redo();
            require(assembly.clipById(movedId).timelineStartMillis === facts.movedStartMillis,
                "redo did not restore the moved clip");
            require(timeline.itemAt(0).crossfades.length === facts.movedCrossfades,
                "redo did not restore the moved clip's crossfades");
            require(shell.flushDrafts(), "redo could not be checkpointed");
            independentEditor.saveProject(url("Dense moved.wave"));
            stage = 30;
            break;
        case 30:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            facts.denseUndoRedo = true;
            stage = 5;
            break;
        case 40:
            require(!player.errorText && !preview.errorText, player.errorText || preview.errorText);
            if (!player.playing || !player.firstDeviceReadWallMillis() || !assembly.previewCurrent) return;
            facts.sectionFirstDeviceMillis = player.firstDeviceReadWallMillis() - tailStarted;
            gestures = 0;
            sampleFrames();
            player.armAuditionContinuityCheck();
            stage = 41;
            break;
        case 41:
            if (++gestures <= 16) {
                viewport.contentX += gestures % 4 < 2 ? 64 : -64;
                viewport.contentY = Math.min(viewport.contentHeight - viewport.height, (gestures % 8) * 130);
                assembly.zoomBy(gestures % 2 ? 1.15 : 1 / 1.15);
                return;
            }
            facts.panZoomDevice = player.finishAuditionContinuityCheck();
            facts.panZoom = frameResult();
            assembly.stopPlayback();
            viewport.contentY = 0;
            interviewScroll = viewport.contentX;
            interviewZoom = assembly.pixelsPerSecond;
            assembly.selectClip(interviewTrack, interviewClip);
            assembly.openClipEditor();
            stage = 42;
            break;
        case 42:
            require(!shell.multitrack && shell.clipId === interviewClip, "the clip did not open in the waveform editor");
            shell.showMultitrack();
            stage = 43;
            break;
        case 43:
            require(shell.multitrack && Math.abs(viewport.contentX - interviewScroll) < 1
                && Math.abs(assembly.pixelsPerSecond - interviewZoom) < 0.01,
                "switching workspaces lost the timeline viewport");
            facts.modeSwitchPreservedView = true;
            assembly.seekTo(2684000);
            viewport.contentX = Math.max(0, assembly.laneXAtTime(2684000) - 240);
            player.armFirstDeviceReadTiming();
            facts.tailPreparingBeforePlay = preview.preparingPlayback;
            tailStarted = Date.now();
            assembly.togglePlayback();
            facts.tailPlayCallMillis = Date.now() - tailStarted;
            facts.tailPreparingAfterPlay = preview.preparingPlayback;
            stage = 44;
            break;
        case 44: {
            require(!player.errorText && !preview.errorText, player.errorText || preview.errorText);
            if (!player.playing || !player.firstDeviceReadWallMillis() || player.position < 2684060) return;
            facts.tailFirstDeviceMillis = player.firstDeviceReadWallMillis() - tailStarted;
            facts.tailPreparationWasRunning = preview.preparingPlayback;
            const stop = findItem(assembly, "stopAssemblyTransport");
            require(stop && stop.enabled, "the timeline Stop control is unavailable");
            stop.clicked();
            require(!player.active && !preview.preparingPlayback && assembly.playheadMillis === 0,
                "stopping the transport left a pending playback preparation");
            assembly.selectClip(interviewTrack, interviewClip);
            const muted = !!assembly.clipById(interviewClip).muted;
            assembly.setClipValue("muted", !muted);
            require(assembly.clipById(interviewClip).muted === !muted, "the interview clip mute did not apply");
            assembly.undo();
            require(assembly.clipById(interviewClip).muted === muted, "interview undo did not restore the clip");
            require(shell.flushDrafts(), "the interview could not be checkpointed");
            independentEditor.saveProject(url("Interview viewport roundtrip.wave"));
            stage = 45;
            break;
        }
        case 45:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            assembly.selectTimeRange(interviewRange.start, interviewRange.end);
            require(assembly.selectedTimeRange.start === interviewRange.start
                && assembly.selectedTimeRange.end === interviewRange.end, "the interview range did not select");
            stage = 5;
            break;
        }
    }
    Connections {
        target: player
        enabled: smoke.stage === 23 && smoke.releaseStarted > 0
        function onStateChanged(): void {
            if (!player.active && !smoke.releaseDeviceArmed) {
                smoke.releaseDeviceArmed = true;
                smoke.facts.stoppedMillis = Date.now() - smoke.releaseStarted;
                player.armFirstDeviceReadTiming();
            }
        }
    }
    Connections {
        target: soundAssemblyController
        enabled: smoke.releaseStarted > 0 && (smoke.stage === 23 || smoke.stage === 24)
        function onStateChanged(): void {
            if (smoke.facts.preparationStartedMillis === undefined && soundAssemblyController.running)
                smoke.facts.preparationStartedMillis = Date.now() - smoke.releaseStarted;
        }
    }
    Connections {
        target: smoke.assembly
        enabled: smoke.releaseStarted > 0 && (smoke.stage === 23 || smoke.stage === 24)
        function onDocumentChanged(): void {
            smoke.releaseDocumentTimes.push(Date.now() - smoke.releaseStarted);
        }
    }
    FrameAnimation {
        running: (smoke.stage >= 21 && smoke.stage <= 23 || smoke.stage === 41) && !smoke.reportJson
        onTriggered: {
            const now = Date.now();
            if (smoke.previousFrame) smoke.frameTimes.push(now - smoke.previousFrame);
            smoke.previousFrame = now;
        }
    }
    Timer {
        interval: 120
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                smoke.require(++smoke.ticks < (smoke.longInterview ? 14500 : 900), "production rehearsal timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
