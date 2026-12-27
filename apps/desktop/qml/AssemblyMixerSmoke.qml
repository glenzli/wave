//! Native preview, export and reopen checks on a private copy of a Wave project.
pragma ComponentBehavior: Bound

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
    property var savedMix: null

    function require(condition, message) {
        if (!condition) throw new Error(message);
    }

    function setUpMix() {
        const dialogue = assembly.addMixBus();
        const space = assembly.addMixBus();
        require(dialogue.length && space.length, "creating two mix buses failed");
        const sourceClips = [];
        for (const track of assembly.tracks)
            for (const clip of track.clips)
                sourceClips.push(clip);
        const highPass = {kind: "high_pass", enabled: true, cutoffHertz: 80};
        const compressor = {kind: "compressor", enabled: true, thresholdCentibels: -2000,
            ratioTenths: 25, attackMillis: 10, releaseMillis: 120, makeupCentibels: 150};
        assembly.mutate(next => {
            next.name = "对白与环境声 · 十二轨混音";
            next.buses[0].name = "对白总线";
            next.buses[0].gainCentibels = -150;
            next.buses[0].inserts = [{kind: "equalizer", enabled: true,
                lowCentibels: -120, midCentibels: 150, midHertz: 2100, highCentibels: 50}];
            next.buses[1].name = "空间返回";
            next.buses[1].inserts = [{kind: "reverb", enabled: true, mixPercent: 100,
                decayMillis: 1400, preDelayMillis: 18}];
            next.tracks[0].inserts = [highPass, compressor];
            next.tracks[0].outputBusId = dialogue;
            next.tracks[0].sends = [{busId: space, gainCentibels: -1450}];
            for (let i = next.tracks.length; i < 12; ++i) {
                const template = sourceClips[i % sourceClips.length];
                const length = Math.min(850, template.sourceEndMillis - template.sourceStartMillis);
                const clip = Object.assign({}, template, {
                    id: backend.newAssemblyObjectId(),
                    sourceEndMillis: template.sourceStartMillis + length,
                    timelineStartMillis: 700 + 550 * i,
                    fadeInMillis: 40,
                    fadeOutMillis: 120,
                    gainEnvelope: {enabled: false, points: []}
                });
                next.tracks.push({
                    id: backend.newAssemblyObjectId(), name: "剪辑层 " + (i + 1),
                    gainCentibels: -2000, panPercent: i % 2 ? -30 : 30,
                    muted: false, solo: false, clips: [clip],
                    sends: [{busId: space, gainCentibels: -1800}]
                });
            }
        });
        require(assembly.tracks.length === 12 && assembly.tracks[11].clips.length === 1,
            "a populated twelfth track is missing");
        require(assembly.saveRevision(), "saving the routed mixer revision failed");
    }

    function exportTo(fileName, revision, range) {
        soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        const destination = "file://" + fixtureRoot + "/" + fileName;
        if (range)
            soundAssemblyController.exportAssembly(revision, destination, range.start, range.end);
        else
            soundAssemblyController.exportAssembly(revision, destination);
    }

    function step() {
        require(!independentEditor.errorText, independentEditor.errorText);
        require(!soundAssemblyController.errorText, soundAssemblyController.errorText);
        switch (stage) {
        case 0:
            if (independentEditor.busy || shell.assets.length < 2)
                return;
            shell.showMultitrack();
            require(assembly.hasDocument, "could not open the multitrack fixture");
            if (reopening) {
                require(assembly.tracks.length === 12 && assembly.buses.length === 2, "routes did not reopen");
                require(assembly.tracks[0].inserts.length === 2
                    && assembly.tracks[0].sends[0].gainCentibels === -1800
                    && assembly.buses[1].inserts[0].mixPercent === 100, "mixer controls did not reopen");
                exportTo("reopened.wav", assembly.document);
                stage = 7;
                return;
            }
            require(assembly.totalClipCount() >= 2, "use a project with at least two local clips");
            setUpMix();
            assembly.fitProject();
            assembly.openTrackMixer(0);
            assembly.seekTo(1300);
            assembly.preview();
            stage = 1;
            break;
        case 1:
            if (soundAssemblyController.running || !player.playing || assembly.playheadMillis < 1550)
                return;
            require(assembly.previewCurrent && player.assemblyTrackPeaks.length === 12,
                "live preview or track meters are missing");
            assembly.setTrackValue(0, "sends", [{busId: assembly.buses[1].id, gainCentibels: -1800}]);
            assembly.setBusValue(0, "gainCentibels", -200);
            require(assembly.previewCurrent && player.playing, "send or bus fader stopped playback");
            facts.previewMillis = assembly.playheadMillis;
            facts.meterTracks = player.assemblyTrackPeaks.length;
            facts.liveFaders = true;
            assembly.stopPlayback();
            require(assembly.saveRevision(), "saving the auditioned settings failed");
            savedMix = assembly.clone(assembly.document);
            exportTo("mix.wav", savedMix);
            stage = 2;
            break;
        case 2:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "routed mix export failed");
            facts.exportPath = soundAssemblyController.outputPath;
            facts.integratedLufs = soundAssemblyController.integratedLufs;
            facts.truePeakDbtp = soundAssemblyController.truePeakDbtp;
            facts.durationMillis = assembly.durationMillis;
            facts.buses = savedMix.buses.length;
            facts.tracks = savedMix.tracks.length;
            independentEditor.saveProject("file://" + fixtureRoot + "/Mixer demo.wave");
            stage = 3;
            break;
        case 3:
            if (independentEditor.busy) return;
            assembly.setBusValue(1, "muted", true);
            require(assembly.saveRevision(), "saving the return mute comparison failed");
            exportTo("space-muted.wav", assembly.document);
            stage = 4;
            break;
        case 4:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "muted bus export failed");
            facts.mutedExportPath = soundAssemblyController.outputPath;
            // The first source ends before the selection. Only its wet return
            // should sound in the selected gap before the second clip.
            assembly.mutate(next => {
                next.tracks = next.tracks.slice(0, 2);
                const first = next.tracks[0].clips[0];
                first.timelineStartMillis = 0;
                first.sourceEndMillis = first.sourceStartMillis + 600;
                first.fadeInMillis = 0;
                first.fadeOutMillis = 0;
                next.tracks[1].clips[0].timelineStartMillis = 2000;
                next.buses[1].muted = false;
            });
            require(assembly.saveRevision(), "could not stage the reverb tail fixture");
            exportTo("tail-reference.wav", assembly.document);
            stage = 8;
            break;
        case 7:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "reopened mixer export failed");
            facts.reopenedExportPath = soundAssemblyController.outputPath;
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        case 8:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "reverb tail reference export failed");
            facts.tailReferencePath = soundAssemblyController.outputPath;
            assembly.selectTimeRange(820, 1320);
            require(!assembly.dirty && assembly.previewRangeStart === 820 && assembly.previewRangeEnd === 1320,
                "transient selection changed the project or preview bounds");
            assembly.preview();
            stage = 9;
            break;
        case 9:
            require(!player.errorText, player.errorText);
            if (soundAssemblyController.running || !assembly.previewCurrent || player.position <= 0)
                return;
            require(player.duration === 500, "range preview duration differs");
            facts.rangePreviewMillis = player.duration;
            assembly.stopPlayback();
            exportTo("tail-selection.wav", assembly.document, assembly.selectedTimeRange);
            stage = 10;
            break;
        case 10:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "exact range export failed");
            facts.tailSelectionPath = soundAssemblyController.outputPath;
            reportJson = JSON.stringify({ok: true, facts: facts});
            break;
        }
    }

    Timer {
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        repeat: true
        interval: 120
        onTriggered: {
            try {
                if (++smoke.ticks > 750) throw new Error("Mixer validation timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
