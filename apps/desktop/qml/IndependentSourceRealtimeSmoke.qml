//! Exercises the source timeline under a real device callback using a steady test signal.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var editor
    required property string fixtureRoot
    property bool parallelExport: false
    property int inputSpacingMicros: 0
    property string reportJson: ""
    property int stage: 0
    property int motions: 0
    property int seekIndex: 0
    property int burst: 0
    property double started: 0
    property double gainStarted: 0
    property double lastGainInputMicros: 0
    property double originalPeak: 0
    property var facts: ({seeks: [], gain: {deltaHeardMs: -1, unownedMoves: 0, maxInputMs: 0, inputs: []}})
    readonly property int initialCue: 200000
    readonly property int pausedCue: 416357
    readonly property var destinations: [[24345, 301211, 592137], [88522, 430700, 134573], [545002, 155711, 382463]]
    readonly property var exportOptions: ({format: "flac24", sampleRate: 48000, channels: 2})

    function require(condition: bool, message: string): void {
        if (!condition) throw new Error(message);
    }

    function itemNamed(item: Item, name: string): Item {
        if (item.objectName === name) return item;
        for (const child of item.children) {
            const match = itemNamed(child, name);
            if (match) return match;
        }
        return null;
    }

    function continueExportInBackground(): void {
        const button = itemNamed(editor.exportDialog.contentItem, "closeSoundExport");
        require(button && button.enabled && renderExporter.running, "could not continue export in the background");
        button.clicked();
    }

    function beginGainDrag(): void {
        editor.timeline.beginGesture("gain", "");
        gainStarted = started = Date.now();
        stage = 2;
    }

    function zoomAround(cue: int, scale: real): void {
        const timeline = editor.timeline;
        timeline.fitAll();
        timeline.setZoomAround(timeline.timeToX(cue), scale, true);
        require(timeline.xToTime(timeline.timeToX(cue)) === cue, "zoom changed the edit coordinate");
    }

    function step(): void {
        const timeline = editor.timeline;
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy || !editor.hasAsset) return;
            require(editor.asset.durationMillis >= 599000, "expected the ten-minute test signal");
            player.volume = 0.08;
            player.armAuditionContinuityCheck(-1, true);
            player.armFirstDeviceReadTiming(initialCue * 48);
            timeline.seekRequested(initialCue);
            started = Date.now();
            stage = 1;
            return;
        case 1:
            if (!player.firstDeviceReadWallMillis() || player.position < initialCue + 100 || player.auditionDevicePeak() <= 0)
                return;
            require(player.firstDeviceReadStartFrame() === initialCue * 48, "startup played the wrong source frame");
            originalPeak = player.auditionDevicePeak();
            player.armAuditionContinuityCheck(-1, true);
            require(player.beginSourceGainObservation(), "could not arm source gain observation");
            if (parallelExport) {
                editor.openExport();
                editor.debugExport("file://" + fixtureRoot + "/load.flac", exportOptions);
                require(editor.exportDialog.visible && renderExporter.running, "could not start the parallel export");
                continueExportInBackground();
                facts.backgroundExport = {};
                started = Date.now();
                stage = 11;
                return;
            }
            beginGainDrag();
            return;
        case 2: {
            const peak = player.auditionDevicePeak();
            if (facts.gain.deltaHeardMs < 0 && peak > 0 && peak < originalPeak * 0.75)
                facts.gain.deltaHeardMs = Date.now() - gainStarted;
            if (motions < 24) {
                if (inputSpacingMicros > 0 && player.sourceGainObservationMicros() - lastGainInputMicros < inputSpacingMicros)
                    return;
                const before = Date.now();
                if (motions % 4 === 0) zoomAround(initialCue + 400, 4 + motions);
                const centibels = -50 * ++motions;
                const input = {centibels, exportRunning: renderExporter.running,
                    micros: player.sourceGainObservationMicros()};
                timeline.gainRequested(centibels);
                input.returnedMicros = player.sourceGainObservationMicros();
                lastGainInputMicros = input.micros;
                facts.gain.inputs.push(input);
                facts.gain.maxInputMs = Math.max(facts.gain.maxInputMs, Date.now() - before);
                if (!editor.ownsActivePlayback()) facts.gain.unownedMoves++;
                return;
            }
            timeline.endGesture();
            started = Date.now();
            stage = 3;
            return;
        }
        case 3: {
            const peak = player.auditionDevicePeak();
            if (facts.gain.deltaHeardMs < 0 && peak > 0 && peak < originalPeak * 0.75)
                facts.gain.deltaHeardMs = Date.now() - gainStarted;
            if (Date.now() - started < 480) return;
            facts.gain.finalDeviceRatio = peak / originalPeak;
            facts.gain.device = player.finishAuditionContinuityCheck();
            require(editor.adjustment.gainCentibels === -1200 && editor.canUndo, "the gain drag did not produce one edit");
            const undoInput = {centibels: 0, exportRunning: renderExporter.running,
                micros: player.sourceGainObservationMicros()};
            timeline.undoRequested();
            undoInput.returnedMicros = player.sourceGainObservationMicros();
            facts.gain.inputs.push(undoInput);
            require(editor.adjustment.gainCentibels === 0, "one undo did not restore source gain");
            player.armAuditionContinuityCheck(-1, true);
            started = Date.now();
            stage = 4;
            return;
        }
        case 4:
            if (Date.now() - started < 260) return;
            facts.gain.undoneDeviceRatio = player.auditionDevicePeak() / originalPeak;
            facts.gain.undoDevice = player.finishAuditionContinuityCheck();
            facts.gain.observation = player.finishSourceGainObservation();
            require(facts.gain.observation.changes.length > 0, "no gain change reached the audio device");
            if (inputSpacingMicros > 0)
                require(facts.gain.observation.changes.length === facts.gain.inputs.length,
                    "a spaced gain input did not reach the audio device");
            require(facts.gain.observation.nonfinite === 0, "a gain change produced a nonfinite sample");
            require(facts.gain.observation.maxSampleStep < originalPeak * 0.06, "a gain change produced a discontinuity");
            stage = 5;
            return;
        case 5: {
            const cue = destinations[burst][seekIndex];
            const last = seekIndex === destinations[burst].length - 1;
            zoomAround(cue, 16);
            if (last) {
                player.armFirstDeviceReadTiming(cue * 48);
                player.armAuditionContinuityCheck(cue * 48);
            }
            const before = Date.now();
            timeline.seekRequested(timeline.xToTime(timeline.timeToX(cue)));
            facts.seeks.push({cue, commandMs: Date.now() - before, displayedMillis: player.position});
            seekIndex++;
            if (last) {
                started = before;
                stage = 6;
            }
            return;
        }
        case 6: {
            const last = facts.seeks[facts.seeks.length - 1];
            if (!player.firstDeviceReadWallMillis() || player.position < last.cue + 120) return;
            last.firstAudioMs = player.firstDeviceReadWallMillis() - started;
            last.firstAudioFrame = player.firstDeviceReadStartFrame();
            last.device = player.finishAuditionContinuityCheck();
            require(last.firstAudioFrame === last.cue * 48, "seek reached the wrong device frame");
            seekIndex = 0;
            if (++burst < destinations.length) { stage = 5; return; }
            timeline.playPauseRequested();
            require(player.paused, "could not pause source playback");
            player.armFirstDeviceReadTiming(pausedCue * 48);
            timeline.seekRequested(pausedCue);
            started = Date.now();
            stage = 7;
            return;
        }
        case 7:
            if (Date.now() - started < 120) return;
            require(player.paused && !player.firstDeviceReadWallMillis(), "seeking while paused started audio");
            require(player.position === pausedCue, "paused cursor did not settle at the selected frame");
            timeline.playPauseRequested();
            started = Date.now();
            stage = 8;
            return;
        case 8:
            if (!player.firstDeviceReadWallMillis()) return;
            require(player.firstDeviceReadStartFrame() === pausedCue * 48, "resume played the wrong source frame");
            facts.pausedResume = {cue: pausedCue, frame: player.firstDeviceReadStartFrame(),
                firstAudioMs: player.firstDeviceReadWallMillis() - started};
            player.stop();
            started = Date.now();
            stage = 9;
            return;
        case 9:
            if (renderExporter.running) return;
            if (parallelExport) {
                require(renderExporter.hasResult, renderExporter.errorText || "parallel export failed");
                editor.openExport();
                require(editor.exportDialog.outputAvailable && renderExporter.outputPath.endsWith("/load.flac"),
                    "reopening a completed export lost its receipt");
                facts.backgroundExport.receiptReopened = true;
                editor.exportDialog.close();
            }
            editor.redo();
            require(editor.adjustment.gainCentibels === -1200, "redo did not restore the authored gain");
            editor.debugExport("file://" + fixtureRoot + "/authored.flac", exportOptions);
            require(renderExporter.running, "could not export the authored gain");
            started = Date.now();
            stage = 10;
            return;
        case 10:
            if (renderExporter.running) return;
            require(renderExporter.hasResult, renderExporter.errorText || "authored gain export failed");
            reportJson = JSON.stringify({ok: true, facts});
            return;
        case 11:
            if (editor.exportDialog.visible) return;
            editor.openExport();
            require(editor.exportDialog.visible && editor.exportDialog.destination.toString().endsWith("/load.flac"),
                "reopening the export lost the active destination");
            facts.backgroundExport.progressReopened = true;
            continueExportInBackground();
            stage = 12;
            return;
        case 12:
            if (editor.exportDialog.visible) return;
            require(timeline.enabled && editor.ownsActivePlayback() && renderExporter.running,
                "background export interrupted timeline editing or playback");
            facts.backgroundExport.timelineUsable = true;
            beginGainDrag();
            return;
        }
    }

    FrameAnimation {
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                smoke.require(!player.errorText, player.errorText);
                smoke.require(!smoke.started || Date.now() - smoke.started < (smoke.stage >= 9 ? 60000 : 12000),
                    "playback or export did not settle");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
