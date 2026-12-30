//! Native mixer effect entry, device audition and portable project round trip.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property string fixtureRoot
    required property bool reopening
    property int stage: 0
    property int ticks: 0
    property string reportJson: ""
    property var facts: ({})
    property var mixer: null
    property var picker: null
    property string voiceId: ""
    property int switchPosition: 0
    property var authoredBeforeAudition: null
    property int revisionBeforeAudition: 0
    property int undoBeforeAudition: 0

    function require(condition, message) {
        if (!condition) throw new Error(message);
    }

    function findControl(item, name) {
        if (!item) return null;
        if (item.objectName === name) return item;
        for (const child of [...(item.children || []), ...(item.resources || [])]) {
            const found = findControl(child, name);
            if (found) return found;
        }
        return null;
    }

    function control(item, name) {
        const result = findControl(item, name);
        require(result && result.enabled, "missing mixer control " + name);
        return result;
    }

    function setValue(key, value) {
        const box = control(mixer, "mixerInsert-0-" + key + "-value");
        box.value = value;
        box.valueModified();
    }

    function search() {
        control(mixer, "mixerAddInsert").clicked();
        picker = control(mixer, "effectCatalogPopup");
    }

    function addMatch(query, effect) {
        if (!picker.opened) return false;
        if (picker.contentItem.searchText !== query) {
            picker.contentItem.searchText = query;
            return false;
        }
        const row = findControl(picker.contentItem, "effectChoice-" + effect);
        if (!row || !row.visible) return false;
        row.clicked();
        return true;
    }

    function exportMix(name) {
        require(!assembly.dirty || assembly.saveRevision(), "could not pin the auditioned revision");
        soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        soundAssemblyController.exportAssembly(assembly.document, "file://" + fixtureRoot + "/" + name);
    }

    function checkSavedSettings() {
        const dialogue = assembly.tracks[0].inserts[0];
        const music = assembly.buses[0].inserts[0];
        require(dialogue.kind === "dynamic_eq" && dialogue.frequencyHertz === 1900
            && dialogue.rangeCentibels === -400, "dynamic EQ settings did not persist");
        require(music.kind === "sidechain_compressor" && music.keyTrackId === assembly.tracks[0].id
            && music.reductionCentibels === 450, "sidechain settings or key did not persist");
        facts.savedInserts = [dialogue, music];
    }

    function step() {
        require(!independentEditor.errorText && !soundAssemblyController.errorText,
            independentEditor.errorText || soundAssemblyController.errorText);
        switch (stage) {
        case 0:
            if (independentEditor.busy) return;
            if (reopening) {
                if (shell.assets.length < 2) return;
                shell.showMultitrack();
                checkSavedSettings();
                exportMix("Reopened.wav");
                stage = 12;
            } else {
                independentEditor.importAudio(["file://" + fixtureRoot + "/Dialogue.wav",
                    "file://" + fixtureRoot + "/Music.wav"]);
                stage = 1;
            }
            break;
        case 1: {
            if (independentEditor.busy || shell.assets.length < 2) return;
            shell.showMultitrack();
            require(assembly.tracks.length === 2, "need two imported source tracks");
            const voice = assembly.tracks.find(track => assembly.sourceName(track.clips[0]).includes("Dialogue"));
            require(voice, "could not identify the dialogue track");
            voiceId = voice.id;
            const musicBus = assembly.addMixBus();
            require(musicBus, "could not create the music bus");
            assembly.mutate(next => {
                if (next.tracks[0].id !== voiceId) next.tracks.reverse();
                next.name = "Dialogue and original Rhythm cue";
                next.tracks[0].name = "Dialogue";
                next.tracks[1].name = "Music";
                next.tracks[1].outputBusId = musicBus;
                next.buses[0].name = "Music bus";
                next.master.limiterEnabled = false;
            });
            assembly.fitProject();
            assembly.openTrackMixer(0);
            mixer = control(assembly, "assemblyMixInspector");
            search();
            stage = 2;
            break;
        }
        case 2:
            if (!addMatch("harshness", "dynamic_eq")) return;
            stage = 3;
            break;
        case 3:
            setValue("frequencyHertz", 1900);
            setValue("rangeCentibels", -400);
            materialPlayer.volume = 0.12;
            assembly.seekTo(1350);
            control(mixer, "mixerInsertAuditionA-0").clicked();
            stage = 13;
            break;
        case 13:
            if (assembly.insertAuditionRole !== "original" || materialPlayer.firstDeviceReadStartFrame() < 0)
                return;
            require(materialPlayer.firstDeviceReadStartFrame() === 1350 * 48, "EQ A started at the wrong device frame");
            materialPlayer.armAuditionContinuityCheck();
            control(mixer, "mixerInsertAuditionB-0").clicked();
            stage = 14;
            break;
        case 14:
            if (assembly.insertAuditionRole !== "candidate") return;
            facts.eqSwitch = materialPlayer.finishAuditionContinuityCheck();
            require(facts.eqSwitch.switches === 1 && facts.eqSwitch.missing_frames === 0
                && facts.eqSwitch.max_frame_delta === 0, "EQ comparison dropped or displaced audio");
            control(mixer, "mixerInsertAuditionStop-0").clicked();
            exportMix("A - Without ducking.wav");
            stage = 4;
            break;
        case 4:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "initial mix export failed");
            mixer.showBuses = true;
            mixer.busId = assembly.buses[0].id;
            search();
            stage = 5;
            break;
        case 5:
            if (!addMatch("ducking", "sidechain_compressor")) return;
            stage = 6;
            break;
        case 6: {
            const key = control(mixer, "mixerInsertKeyTrack-0");
            key.activated(key.model.findIndex(track => track.id === voiceId));
            setValue("reductionCentibels", 450);
            assembly.seekTo(1350);
            authoredBeforeAudition = assembly.authoredJson(assembly.document);
            revisionBeforeAudition = assembly.document.revisionId;
            undoBeforeAudition = assembly.undoStack.length;
            control(mixer, "mixerInsertAuditionA-0").clicked();
            stage = 7;
            break;
        }
        case 7:
            if (assembly.insertAuditionRole !== "original" || materialPlayer.firstDeviceReadStartFrame() < 0)
                return;
            facts.aDeviceFrame = materialPlayer.firstDeviceReadStartFrame();
            require(facts.aDeviceFrame === 1350 * 48, "A started at the wrong device frame");
            switchPosition = materialPlayer.position;
            materialPlayer.armAuditionContinuityCheck();
            control(mixer, "mixerInsertAuditionB-0").clicked();
            stage = 8;
            break;
        case 8:
            if (assembly.insertAuditionRole !== "candidate") return;
            require(materialPlayer.playing && materialPlayer.position >= switchPosition,
                "B jumped back or stopped");
            facts.switch = {from: switchPosition, to: materialPlayer.position,
                timeline: assembly.playheadMillis};
            facts.sidechainSwitch = materialPlayer.finishAuditionContinuityCheck();
            require(facts.sidechainSwitch.switches === 1 && facts.sidechainSwitch.missing_frames === 0
                && facts.sidechainSwitch.max_frame_delta === 0, "sidechain comparison dropped or displaced audio");
            require(assembly.authoredJson(assembly.document) === authoredBeforeAudition
                && assembly.document.revisionId === revisionBeforeAudition
                && assembly.undoStack.length === undoBeforeAudition, "A/B modified the project or undo history");
            require(assembly.checkpointRevision() && assembly.insertAuditionRole === "candidate"
                && materialPlayer.playing, "a recovery checkpoint interrupted the comparison");
            facts.checkpointKeptPlayback = true;
            shell.independentSmokeCapturePath = fixtureRoot + "/Dynamics comparison.png";
            stage = 9;
            break;
        case 9:
            if (!shell.independentSmokeCaptureSucceeded) return;
            control(mixer, "mixerInsertAuditionStop-0").clicked();
            assembly.undo();
            require(assembly.buses[0].inserts[0].reductionCentibels === 600
                && assembly.buses[0].inserts[0].keyTrackId === voiceId,
                "one undo did not restore the parameter and keep the key");
            facts.undo = true;
            assembly.redo();
            checkSavedSettings();
            exportMix("B - With ducking.wav");
            stage = 10;
            break;
        case 10:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "processed mix export failed");
            independentEditor.saveProject("file://" + fixtureRoot + "/Dialogue and music.wave");
            stage = 11;
            break;
        case 11:
            if (independentEditor.busy) return;
            soundAssemblyController.exportStems(assembly.document, "file://" + fixtureRoot, true);
            stage = 12;
            break;
        case 12:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "saved mix or stem export failed");
            facts.outputPath = soundAssemblyController.outputPath;
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        }
    }

    Timer {
        interval: 90
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                if (++smoke.ticks > 600) throw new Error("Dynamics validation timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
