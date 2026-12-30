//! Native device and delivery observation on the synthetic long interview.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property string fixtureRoot
    required property string phase
    readonly property bool baselineBuild: phase.endsWith("-baseline")
    readonly property bool backgroundDelivery: phase.includes("-background")
    readonly property bool probeDelivery: phase.endsWith("-probe")
    readonly property bool tracksOnly: phase.endsWith("-tracks")
    readonly property bool exportOnly: phase.includes("-reference") || phase.includes("-section")
    readonly property int cue: 1351200
    readonly property int pacedSteps: 10
    readonly property int fastSteps: 7
    readonly property var delivery: assembly.deliveryDialog.exporter
    property int guest: -1
    property int ambience: -1
    property int stage: 0
    property int round: 0
    property bool bus: false
    property int motion: 0
    property int startGain: 0
    property int undoCount: 0
    property string authored: ""
    property double started: 0
    property double lastInputMicros: 0
    property double deadline: 0
    property var fader: null
    property string reportJson: ""
    property var facts: ({inputs: [], undo: [], rounds: 0, busGesture: false})

    function require(condition, message) {
        if (!condition) throw new Error(message);
    }

    function findItem(item, name, track) {
        if (item.objectName === name) {
            if (track === undefined) return item;
            for (let parent = item.parent; parent; parent = parent.parent) {
                if (parent.trackIndex !== undefined)
                    return parent.trackIndex === track ? item : null;
            }
        }
        for (const child of item.children || []) {
            const found = findItem(child, name, track);
            if (found) return found;
        }
        return null;
    }

    function gain() {
        return (bus ? assembly.buses[ambience] : assembly.tracks[guest]).gainCentibels;
    }

    function openDelivery() {
        const range = phase.includes("-section") ? {start: cue, end: cue + 6000} : null;
        require(range ? assembly.exportMix(range) : shell.exportAudio(),
            "the normal delivery dialog did not open");
        const dialog = assembly.deliveryDialog;
        require(dialog.applyPreset("package"), "the aligned stem preset is unavailable");
        if (tracksOnly) {
            const output = findItem(dialog.contentItem, "assemblyExportMode");
            require(output, "the normal output control is unavailable");
            output.currentIndex = output.indexOfValue("tracks");
            require(dialog.outputMode === "tracks", "the separate tracks mode is unavailable");
        }
        facts.pinnedRevision = dialog.revision.revisionId;
        dialog.destination = "file://" + fixtureRoot + "/delivery";
        require(dialog.requestExport() && delivery.exporting, "stem delivery did not start");
    }

    function beginGesture() {
        startGain = gain();
        undoCount = assembly.undoStack.length;
        authored = assembly.authoredJson(assembly.document);
        if (bus) {
            assembly.openTrackMixer(guest);
            const inspector = findItem(assembly, "assemblyMixInspector");
            require(inspector, "the mixer inspector did not open");
            inspector.showBuses = true;
            inspector.busId = assembly.buses[ambience].id;
            fader = findItem(inspector, "busGain");
        } else {
            fader = findItem(assembly, "trackGain", guest);
        }
        require(fader?.visible && fader.enabled || (bus && baselineBuild), "the real fader was not available");
        if (fader) fader.gestureStarted();
        if (bus && fader) facts.busGesture = true;
        motion = 0;
        lastInputMicros = 0;
        stage = 4;
    }

    function input(centibels, kind, action) {
        const row = {strip: bus ? "bus" : "track", round, centibels, kind,
            exporting: delivery.exporting, micros: player.sourceGainObservationMicros()};
        action();
        row.returnedMicros = player.sourceGainObservationMicros();
        facts.inputs.push(row);
        lastInputMicros = row.micros;
    }

    function finish() {
        reportJson = JSON.stringify({ok: true, facts});
    }

    function step() {
        require(!player.errorText && !delivery.errorText, player.errorText || delivery.errorText);
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy) return;
            if (!shell.multitrack) shell.showMultitrack();
            require(assembly.hasDocument && assembly.tracks.length === 12
                    && assembly.totalClipCount() === 344 && assembly.durationMillis === 2700000,
                    "the benchmark needs the 45-minute interview project");
            guest = assembly.tracks.findIndex(track => track.name === "02 Guest");
            ambience = assembly.buses.findIndex(strip => strip.name === "Ambience");
            require(guest >= 0 && ambience >= 0, "the interview faders are missing");
            facts.trackId = assembly.tracks[guest].id;
            facts.busId = assembly.buses[ambience].id;
            if (exportOnly) {
                openDelivery();
                stage = 8;
                return;
            }
            player.volume = 0.05;
            assembly.seekTo(cue);
            const preview = findItem(assembly, "assemblyPreviewButton");
            require(preview?.enabled, "the timeline Preview button is unavailable");
            player.armAuditionContinuityCheck(cue * 48);
            player.armFirstDeviceReadTiming(cue * 48);
            started = Date.now();
            preview.clicked();
            stage = 1;
            return;
        case 1:
            if (!player.firstDeviceReadWallMillis() || player.position < cue + 450
                    || soundAssemblyController.running) return;
            require(player.firstDeviceReadStartFrame() === cue * 48, "the first audition frame moved");
            facts.initialFrame = player.firstDeviceReadStartFrame();
            facts.firstDeviceMs = player.firstDeviceReadWallMillis() - started;
            require(player.beginAssemblyFaderObservation(guest, ambience), "could not observe device faders");
            if (backgroundDelivery) {
                facts.exportStartMicros = player.sourceGainObservationMicros();
                openDelivery();
            }
            stage = 2;
            return;
        case 2:
            if (backgroundDelivery && assembly.deliveryDialog.visible) return;
            beginGesture();
            return;
        case 4: {
            if (motion < pacedSteps && player.sourceGainObservationMicros() - lastInputMicros < 115000)
                return;
            if (motion === pacedSteps && player.sourceGainObservationMicros() - lastInputMicros < 400000)
                return;
            if (motion < pacedSteps + fastSteps) {
                const next = startGain - 50 * (motion + 1);
                input(next, motion < pacedSteps ? "paced" : "fast", () => {
                    if (fader) {
                        fader.value = next;
                        fader.edited(next);
                    } else {
                        assembly.setBusValue(ambience, "gainCentibels", next);
                    }
                });
                require(!backgroundDelivery || delivery.exporting, "a fader input missed active stem delivery");
                ++motion;
                return;
            }
            if (fader) {
                const completed = fader;
                const completedBus = bus;
                completed.gestureFinished();
                completed.value = Qt.binding(() => (completedBus
                    ? assembly.buses[ambience] : assembly.tracks[guest]).gainCentibels);
                require(assembly.undoStack.length === undoCount + 1, "the fader gesture did not make exactly one edit");
            }
            require(gain() === startGain - 50 * motion, "the fader release lost its value");
            started = Date.now();
            stage = 5;
            return;
        }
        case 5:
            if (Date.now() - started < 520) return;
            input(startGain, "undo", () => {
                if (fader) {
                    const undo = findItem(shell.header, "undoProjectButton");
                    require(undo?.enabled, "the normal Undo button is disabled");
                    undo.clicked();
                } else {
                    // The previous mixer has a numeric bus control and no bus gesture.
                    assembly.setBusValue(ambience, "gainCentibels", startGain);
                }
            });
            require(gain() === startGain && assembly.authoredJson(assembly.document) === authored,
                "restoring the gain changed another authored value");
            facts.undo.push({strip: bus ? "bus" : "track", oneStep: !!fader});
            started = Date.now();
            stage = 6;
            return;
        case 6:
            if (Date.now() - started < 520) return;
            require(player.playing && assembly.playbackOwned && assembly.previewCurrent,
                "live fader edits or undo interrupted the preview");
            if (bus) ++round;
            bus = !bus;
            if (round < 3) {
                beginGesture();
                return;
            }
            facts.rounds = round;
            facts.device = player.finishAuditionContinuityCheck();
            facts.observation = player.finishAssemblyFaderObservation();
            require(facts.observation.track.changes.length && facts.observation.bus.changes.length,
                "no gain events reached the device");
            if (!backgroundDelivery) {
                player.stop();
                finish();
                return;
            }
            if (probeDelivery) {
                delivery.cancel();
                player.stop();
                stage = 9;
                return;
            }
            require(delivery.exporting, "delivery finished before the later fader revision");
            assembly.setTrackValue(guest, "gainCentibels", assembly.tracks[guest].gainCentibels - 350);
            assembly.setBusValue(ambience, "gainCentibels", assembly.buses[ambience].gainCentibels - 400);
            require(shell.saveProject(false), "Save did not accept the later fader revision");
            stage = 7;
            return;
        case 7:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText && !assembly.dirty, "the later fader revision did not save");
            facts.savedRevision = assembly.document.revisionId;
            require(facts.savedRevision > facts.pinnedRevision
                && assembly.deliveryDialog.revision.revisionId === facts.pinnedRevision,
                "the delivery's revision did not remain pinned");
            player.stop();
            stage = 8;
            return;
        case 8:
            if (delivery.exporting || delivery.running) return;
            require(delivery.hasResult, "the complete stem delivery did not publish");
            facts.packagePath = delivery.outputPath;
            facts.packageRevision = assembly.deliveryDialog.revision.revisionId;
            require(delivery.hasMixLoudness === !tracksOnly, "the delivery reported the wrong mix loudness state");
            facts.mixLoudness = delivery.hasMixLoudness
                ? {integratedLufs: delivery.integratedLufs, truePeakDbtp: delivery.truePeakDbtp} : null;
            finish();
            return;
        case 9:
            if (delivery.exporting || delivery.running) return;
            require(!delivery.hasResult, "the timing probe published a cancelled stem package");
            finish();
            return;
        }
    }

    FrameAnimation {
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            if (!smoke.deadline) smoke.deadline = Date.now() + 700000;
            try {
                smoke.require(Date.now() < smoke.deadline, "the fader rehearsal timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
