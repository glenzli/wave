//! Measures the real mixer controls at the producer and device on private projects.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property string fixtureRoot
    required property bool longProject
    required property bool reopening
    property int stage: 0
    property int ticks: 0
    property int trackIndex: -1
    property int busIndex: -1
    property int eqSlot: -1
    property int sidechainSlot: -1
    property int gesture: 0
    property int motion: 0
    property int undoBefore: 0
    property int lastReleaseValue: 0
    property int switchPosition: 0
    property double lastInput: 0
    property var mixer: null
    property var fader: null
    property var inputs: []
    property var facts: ({observations: [], gestures: [], switchChecks: [], sidechainMeter: [], trackMeters: {}})
    property string reportJson: ""
    readonly property int cue: longProject ? 1351200 : 1350
    readonly property int comparisonCue: longProject ? cue : 12350
    readonly property int lastSample: longProject ? 1359200 : 19000
    readonly property var gestureKeys: ["frequencyHertz", "thresholdCentibels", "releaseMillis"]
    readonly property var values: [
        [825, 1470, 3200, 6600, 1040, 1900, 4100, 1320, 1900, 2260],
        [-2150, -3000, -3850, -2600, -3250, -2850, -3400, -2600, -3000, -3150],
        [130, 510, 210, 620, 170, 440, 270, 510, 240, 380]
    ]

    function require(ok, message) {
        if (!ok) throw new Error(message);
    }
    function findControl(parent, name) {
        if (!parent) return null;
        if (parent.objectName === name) return parent;
        for (const child of [...(parent.children || []), ...(parent.resources || [])]) {
            const found = findControl(child, name);
            if (found) return found;
        }
        return null;
    }
    function click(name) {
        const button = findControl(mixer, name);
        require(button?.visible && button.enabled, "missing mixer action " + name);
        button.clicked();
    }
    function selectedEffect() {
        return gesture === 0 ? assembly.tracks[trackIndex].inserts[eqSlot]
                             : assembly.buses[busIndex].inserts[sidechainSlot];
    }
    function beginGesture() {
        const slot = gesture === 0 ? eqSlot : sidechainSlot;
        const field = findControl(mixer, "mixerInsert-" + slot + "-" + gestureKeys[gesture]);
        fader = findControl(field, field?.objectName + "-fader");
        require(fader?.visible && fader.enabled, "the live parameter slider is unavailable");
        if (gesture === 2) lastReleaseValue = selectedEffect().releaseMillis;
        undoBefore = assembly.undoStack.length;
        lastInput = 0;
        motion = 0;
        fader.gestureStarted();
        stage = 4;
    }
    function exportMix(name) {
        const revision = assembly.dirty ? assembly.saveRevision() : assembly.document;
        require(revision, "could not save mix state");
        soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        soundAssemblyController.exportAssembly(revision, "file://" + fixtureRoot + "/" + name,
            longProject ? cue : 0, lastSample);
    }
    function savedSettings() {
        return {
            eq: assembly.tracks[trackIndex].inserts[eqSlot],
            sidechain: assembly.buses[busIndex].inserts[sidechainSlot]
        };
    }
    function verifySwitch() {
        const result = materialPlayer.finishAuditionContinuityCheck();
        require(result.switches === 1 && result.missing_frames === 0 && result.max_frame_delta === 0,
            "switch interrupted or displaced audio");
        facts.switchChecks.push(result);
    }
    function verifyTrackMeter(role) {
        const music = assembly.tracks.findIndex(track => track.name === "Music");
        const row = findControl(assembly, "assemblyTimelineTracks").itemAt(music);
        const peak = row?.meterPeaks.left;
        const expected = materialPlayer.assemblyTrackPeaks[music]?.left;
        require(Number.isFinite(peak) && peak > -70 && peak === expected,
            "the timeline meter did not follow " + role + ": " + peak + " vs " + expected);
        facts.trackMeters[role] = peak;
    }
    function step() {
        require(!independentEditor.errorText && !soundAssemblyController.errorText
            && !assembly.errorText && !player.errorText && !materialPlayer.errorText,
            independentEditor.errorText || soundAssemblyController.errorText
            || assembly.errorText || player.errorText || materialPlayer.errorText);
        if (!longProject && assembly.insertAuditionRole === "candidate") {
            const millis = materialPlayer.position;
            const gain = materialPlayer.assemblyDynamicsGainDb(true, busIndex, sidechainSlot);
            const readings = facts.sidechainMeter;
            if (Number.isFinite(gain) && millis !== readings[readings.length - 1]?.millis)
                readings.push({millis, gain});
        }
        switch (stage) {
        case 0:
            if (independentEditor.busy || !shell.ready || shell.assets.length < 2) return;
            shell.showMultitrack();
            require(assembly.durationMillis === (longProject ? 2700000 : 19000)
                && assembly.tracks.length === (longProject ? 12 : 2)
                && assembly.totalClipCount() === (longProject ? 344 : 2), "incorrect fixture geometry");
            facts.project = {durationMillis: assembly.durationMillis, tracks: assembly.tracks.length,
                clips: assembly.totalClipCount()};
            trackIndex = assembly.tracks.findIndex(track => track.name === (longProject ? "02 Guest" : "Dialogue"));
            busIndex = assembly.buses.findIndex(bus => bus.name === (longProject ? "Ambience" : "Music bus"));
            require(trackIndex >= 0 && busIndex >= 0, "could not locate dialogue and target bus");
            if (longProject && !reopening) {
                assembly.mutate(next => {
                    next.tracks[trackIndex].inserts = (next.tracks[trackIndex].inserts || []).concat({kind: "dynamic_eq", enabled: true, frequencyHertz: 1900,
                        qHundredths: 150, thresholdCentibels: -3200, rangeCentibels: -400,
                        attackMillis: 18, releaseMillis: 160});
                    next.buses[busIndex].inserts = (next.buses[busIndex].inserts || []).concat({kind: "sidechain_compressor", enabled: true,
                        keyTrackId: next.tracks[trackIndex].id, thresholdCentibels: -3800, ratioTenths: 30,
                        attackMillis: 25, holdMillis: 140, releaseMillis: 320, reductionCentibels: 450});
                });
            }
            eqSlot = assembly.tracks[trackIndex].inserts.findIndex(effect => effect.kind === "dynamic_eq");
            sidechainSlot = assembly.buses[busIndex].inserts.findIndex(effect => effect.kind === "sidechain_compressor");
            require(eqSlot >= 0 && sidechainSlot >= 0, "the two effects were not loaded");
            if (reopening) {
                facts.settings = savedSettings();
                exportMix("Reopened.wav");
                stage = 14;
                return;
            }
            assembly.openTrackMixer(trackIndex);
            mixer = findControl(assembly, "assemblyMixInspector");
            require(mixer, "mixer missing");
            mixer.showEffectChain();
            mixer.openInsert = eqSlot;
            if (longProject) {
                // Keep the whole project open. Compare a bounded window at its middle.
                assembly.selectTimeRange(cue, lastSample);
                stage = 7;
                return;
            }
            mixer.openInsert = eqSlot;
            player.volume = 0.12;
            assembly.seekTo(cue);
            player.armFirstDeviceReadTiming(cue * 48);
            player.armAuditionContinuityCheck(cue * 48);
            findControl(assembly, "assemblyPreviewButton").clicked();
            stage = 1;
            return;
        case 1:
            if (!player.firstDeviceReadWallMillis() || soundAssemblyController.running) return;
            require(player.firstDeviceReadStartFrame() === cue * 48 && player.beginAssemblyDynamicsObservation(),
                "the actual device or EQ observation was not ready");
            beginGesture();
            return;
        case 4: {
            const target = gesture === 0 ? player : materialPlayer;
            require(target.playing, "drag stopped playback");
            const now = target.sourceGainObservationMicros();
            const paced = motion < 7;
            if (motion === 7 && now - lastInput < 190000) return;
            if (paced && now - lastInput < 115000) return;
            if (motion < values[gesture].length) {
                const value = values[gesture][motion++];
                const raw = gesture === 0 ? 1000 * Math.log(value / 40) / Math.log(16000 / 40) : value;
                lastInput = now;
                fader.value = raw;
                fader.edited(raw);
                inputs.push({gesture, value, paced, micros: now, returned: target.sourceGainObservationMicros()});
                return;
            }
            if (now - lastInput < 170000) return;
            require(assembly.undoStack.length === undoBefore, "drag appended uncommitted history");
            fader.gestureFinished();
            require(assembly.undoStack.length === undoBefore + 1
                && selectedEffect()[gestureKeys[gesture]] === values[gesture][values[gesture].length - 1],
                "release did not make exactly one correctly valued edit");
            require(target.playing, "release stopped playback");
            facts.gestures.push({key: gestureKeys[gesture], count: values[gesture].length});
            if (gesture === 0) {
                facts.observations.push({inputs: inputs.slice(), changes: player.finishAssemblyDynamicsObservation(),
                    device: player.finishAuditionContinuityCheck()});
                inputs = [];
                assembly.stopTransport();
                stage = 7;
            } else if (gesture === 1) {
                ++gesture;
                beginGesture();
            } else {
                stage = 10;
            }
            return;
        }
        case 7:
            materialPlayer.volume = 0.12;
            mixer.showBuses = true;
            mixer.busId = assembly.buses[busIndex].id;
            mixer.openInsert = sidechainSlot;
            assembly.seekTo(comparisonCue);
            click("mixerInsertAuditionA-" + sidechainSlot);
            stage = 8;
            return;
        case 8:
            if (assembly.insertAuditionRole !== "original" || materialPlayer.firstDeviceReadStartFrame() < 0)
                return;
            if (!longProject) {
                const music = assembly.tracks.findIndex(track => track.name === "Music");
                if (!(materialPlayer.assemblyTrackPeaks[music]?.left > -70)) {
                    require(materialPlayer.position < comparisonCue + 350, "no track meter tick during A");
                    return;
                }
            }
            require(materialPlayer.firstDeviceReadStartFrame() === (longProject ? 0 : comparisonCue * 48),
                "wrong A first frame");
            if (!longProject) verifyTrackMeter("A");
            switchPosition = materialPlayer.position;
            materialPlayer.armAuditionContinuityCheck();
            click("mixerInsertAuditionB-" + sidechainSlot);
            stage = 9;
            return;
        case 9:
            if (assembly.insertAuditionRole !== "candidate") return;
            require(materialPlayer.position >= switchPosition, "B jumped back");
            verifySwitch();
            if (!longProject) {
                require(materialPlayer.beginAssemblyDynamicsObservation(), "could not arm sidechain observation");
                materialPlayer.armAuditionContinuityCheck();
                gesture = 1;
                beginGesture();
            } else {
                gesture = 2;
                const target = findControl(mixer, "mixerInsert-" + sidechainSlot + "-releaseMillis-value");
                undoBefore = assembly.undoStack.length;
                target.value = 380;
                target.valueModified();
                require(assembly.insertAuditionRole === "candidate" && assembly.undoStack.length === undoBefore + 1,
                    "editing the long comparison interrupted it");
                lastReleaseValue = 320;
                stage = 10;
            }
            return;
        case 10:
            if (!longProject) {
                facts.observations.push({inputs: inputs.slice(), changes: materialPlayer.finishAssemblyDynamicsObservation(),
                    device: materialPlayer.finishAuditionContinuityCheck()});
            }
            assembly.undo();
            require(assembly.buses[busIndex].inserts[sidechainSlot].releaseMillis === lastReleaseValue
                && assembly.undoStack.length === undoBefore && assembly.insertAuditionRole === "candidate"
                && materialPlayer.playing, "undo did not restore the live release in one step");
            facts.undoKeptPlaying = true;
            if (longProject) {
                stage = 15;
            } else {
                verifyTrackMeter("B");
                const meter = findControl(mixer, "mixerInsertMeter-" + sidechainSlot);
                facts.meterGain = meter?.gain;
                shell.independentSmokeCapturePath = fixtureRoot + "/Live dynamics.png";
                stage = 11;
            }
            return;
        case 11:
            if (!shell.independentSmokeCaptureSucceeded) return;
            stage = 15;
            return;
        case 15:
            if (!longProject && materialPlayer.position < 16600) return;
            materialPlayer.armAuditionContinuityCheck();
            click("mixerInsertAuditionA-" + sidechainSlot);
            stage = 16;
            return;
        case 16:
            if (assembly.insertAuditionRole !== "original") return;
            verifySwitch();
            assembly.stopInsertAudition();
            require(!assembly.trackMeterPeaks.length, "the timeline retained comparison meters after stopping");
            facts.settings = savedSettings();
            exportMix("Before reopen.wav");
            stage = 12;
            return;
        case 12:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "mix export failed");
            independentEditor.saveProject("file://" + fixtureRoot + "/Live dynamics.wave");
            stage = 13;
            return;
        case 13:
            if (independentEditor.busy) return;
            reportJson = JSON.stringify({ok: true, facts});
            return;
        case 14:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "reopened export failed");
            reportJson = JSON.stringify({ok: true, facts});
            return;
        }
    }

    Timer {
        interval: 12
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                if (++smoke.ticks > 18_000) throw new Error("Live dynamics validation timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
