//! Native bus loudness, matched comparison and long-project continuity.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property string fixtureRoot
    required property string phase
    readonly property bool longProject: phase.startsWith("mix-loudness-long")
    readonly property bool sustained: longProject && phase.includes("-30s-")
    readonly property bool monitorEnabled: !phase.endsWith("-off")
    readonly property bool backgroundDelivery: phase.includes("-parallel")
    readonly property var delivery: assembly.deliveryDialog.exporter
    readonly property int cue: !longProject ? 10500 : phase.includes("-head-") ? 12000
        : phase.includes("-tail-") ? 2650500 : 1351200
    readonly property int end: longProject ? cue + (sustained ? 30000 : 6500) : 17500
    readonly property int lastSeek: cue === 12000 ? 2664250 : cue === 2650500 ? 1356200 : 12580
    readonly property var seekTargets: [450000, 2620000, 2100000, lastSeek]
    property int seekIndex: 0
    property double lastSeekAt: 0
    property int stage: 0
    property int ticks: 0
    property int busIndex: -1
    property int slot: -1
    property double pressedAt: 0
    property double matchRequestedAt: 0
    property var panel: null
    property var wetRevision: null
    property var report: ({switches: []})
    property string reportJson: ""

    function require(condition, message) {
        if (!condition) throw new Error(message);
    }
    function find(item, name) {
        if (item.objectName === name) return item;
        for (const child of item.children || []) {
            const found = find(child, name);
            if (found) return found;
        }
        return null;
    }
    function click(parent, name) {
        const control = find(parent, name);
        require(control?.visible && control.enabled, "missing action " + name);
        control.clicked();
    }
    function play() {
        player.armFirstDeviceReadTiming(cue * 48);
        player.armAuditionContinuityCheck(cue * 48);
        player.armAssemblyColdTrace();
        report.cueMillis = cue;
        report.continuityMillis = end - cue;
        report.pressedMicros = player.sourceGainObservationMicros();
        pressedAt = Date.now();
        click(assembly, "assemblyPreviewButton");
    }
    function playSelection() {
        assembly.selectTimeRange(cue, end);
        player.armFirstDeviceReadTiming(0);
        player.armAuditionContinuityCheck(0);
        click(assembly, "assemblyPreviewButton");
    }
    function deviceContinuity(transport) {
        const detail = transport.finishAuditionContinuityCheck();
        require(detail.missing_frames === 0 && detail.max_frame_delta === 0, "device audio lost or skipped frames");
        return detail;
    }
    function completeLoudness() {
        const meter = player.assemblyLoudness;
        if (meter.measuredFrames !== (end - cue) * 48)
            return null;
        require(player.firstDeviceReadStartFrame() === 0 && Number.isFinite(meter.shortTermLufs),
            "the full selection was not measured");
        deviceContinuity(player);
        return copyReading(meter);
    }
    function copyReading(reading) {
        return {measuredFrames: reading.measuredFrames, shortTermLufs: reading.shortTermLufs,
            integratedLufs: reading.integratedLufs, truePeakDbtp: reading.truePeakDbtp};
    }
    function deliver(revision, name) {
        soundAssemblyController.exportAssembly(revision, "file://" + fixtureRoot + "/" + name, cue, end);
    }
    function startBackgroundDelivery() {
        require(shell.exportAudio(), "the normal delivery dialog did not open");
        const dialog = assembly.deliveryDialog;
        require(dialog.applyPreset("package"), "the aligned stem preset is unavailable");
        dialog.destination = "file://" + fixtureRoot + "/delivery";
        require(dialog.requestExport() && delivery.exporting, "stem delivery did not start");
    }
    function finishLongPlayback() {
        assembly.stopTransport();
        if (backgroundDelivery) {
            report.exportProgressEnd = delivery.progress;
            delivery.cancel();
            stage = 22;
            return;
        }
        reportJson = JSON.stringify({ok: true, facts: report});
    }

    function step() {
        require(!independentEditor.errorText && !assembly.errorText && !player.errorText
            && !materialPlayer.errorText && !soundAssemblyController.errorText,
            independentEditor.errorText || assembly.errorText || player.errorText
            || materialPlayer.errorText || soundAssemblyController.errorText);
        switch (stage) {
        case 0:
            if (independentEditor.busy || !shell.ready || shell.assets.length < 2) return;
            shell.showMultitrack();
            require(assembly.durationMillis === (longProject ? 2700000 : 19000)
                && assembly.tracks.length === (longProject ? 12 : 2)
                && assembly.totalClipCount() === (longProject ? 344 : 2), "incorrect fixture");
            report.geometry = {millis: assembly.durationMillis, tracks: assembly.tracks.length,
                clips: assembly.totalClipCount()};
            assembly.openTrackMixer(0);
            panel = find(assembly, "assemblyMixInspector");
            require(panel, "mix inspector unavailable");
            player.volume = materialPlayer.volume = 0.12;
            if (monitorEnabled) click(panel, "mixerLoudnessToggle");
            if (longProject) {
                assembly.seekTo(cue);
                if (backgroundDelivery) {
                    startBackgroundDelivery();
                    stage = 21;
                    return;
                }
                play();
                stage = 20;
                return;
            }
            panel.showBuses = true;
            busIndex = assembly.buses.findIndex(bus => bus.name === "Music bus");
            require(busIndex >= 0, "the music bus was not found");
            panel.busId = assembly.buses[busIndex].id;
            slot = assembly.buses[busIndex].inserts.length;
            // A clearly louder effect makes the gain bias measurable in this fixture.
            panel.addInsert("compressor");
            panel.editInsert(slot, "makeupCentibels", 900);
            require(panel.loudnessTarget === busIndex, "the mixer did not arm the selected bus");
            playSelection();
            stage = 1;
            return;
        case 1: {
            const value = completeLoudness();
            if (!value) return;
            report.bus = value;
            find(panel, "mixerLoudnessTarget").activated(1);
            require(panel.loudnessTarget === -1, "the master meter did not arm");
            playSelection();
            stage = 2;
            return;
        }
        case 2: {
            const value = completeLoudness();
            if (!value) return;
            report.master = value;
            wetRevision = assembly.saveRevision();
            require(wetRevision, "could not pin the mix revision");
            soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
            deliver(wetRevision, "Wet mix.wav");
            stage = 3;
            return;
        }
        case 3:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "wet mix export failed");
            report.wet = {lufs: soundAssemblyController.integratedLufs, dbtp: soundAssemblyController.truePeakDbtp};
            soundAssemblyController.exportStems(wetRevision, "file://" + fixtureRoot, true, cue, end);
            stage = 4;
            return;
        case 4:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "bus delivery failed");
            report.stemPath = soundAssemblyController.outputPath;
            assembly.seekTo(cue);
            panel.openInsert = slot;
            click(panel, "mixerInsertAuditionA-" + slot);
            stage = 5;
            return;
        case 5:
            if (assembly.insertAuditionRole !== "original" || materialPlayer.firstDeviceReadStartFrame() < 0
                || !assembly.canMatchInsertLoudness) return;
            require(materialPlayer.firstDeviceReadStartFrame() === 0, "comparison started at the wrong frame");
            matchRequestedAt = Date.now();
            click(panel, "mixerMatchLoudness-" + slot);
            stage = 6;
            return;
        case 6: {
            const match = assembly.insertLoudnessMatch;
            if (match.measuring) return;
            require(match.available && match.startMillis === cue && match.endMillis === end
                && match.firstTrimDb === 0 && match.alternateTrimDb < -0.5
                && Math.abs((match.firstLufs + match.firstTrimDb) - (match.alternateLufs + match.alternateTrimDb)) <= 0.1,
                "the comparison was not measured and matched");
            report.match = match;
            report.matchMillis = Date.now() - matchRequestedAt;
            materialPlayer.armAuditionContinuityCheck();
            click(panel, "mixerInsertAuditionB-" + slot);
            stage = 7;
            return;
        }
        case 7:
            if (assembly.insertAuditionRole !== "candidate") return;
            report.switches.push(deviceContinuity(materialPlayer));
            stage = 14;
            return;
        case 14:
            require(materialPlayer.position < end - cue - 1200, "the live meter stopped updating after the handoff");
            if (!Number.isFinite(materialPlayer.assemblyLoudness.shortTermLufs)) return;
            report.candidateMeter = copyReading(materialPlayer.assemblyLoudness);
            shell.independentSmokeCapturePath = fixtureRoot + "/Loudness.png";
            stage = 8;
            return;
        case 8:
            if (!shell.independentSmokeCaptureSucceeded) return;
            materialPlayer.armAuditionContinuityCheck();
            click(panel, "mixerInsertAuditionA-" + slot);
            stage = 9;
            return;
        case 9: {
            if (assembly.insertAuditionRole !== "original") return;
            report.switches.push(deviceContinuity(materialPlayer));
            require(report.switches.every(item => item.switches === 1), "comparison restarted instead of switching");
            assembly.stopInsertAudition();
            require(!assembly.insertLoudnessMatch.available, "stale match after stopping");
            const bus = wetRevision.buses[busIndex];
            const dry = assembly.documentWithInsert(wetRevision, {bus: true, stripId: bus.id, slot},
                Object.assign({}, bus.inserts[slot], {enabled: false}));
            deliver(dry, "Dry mix.wav");
            stage = 10;
            return;
        }
        case 10:
            if (soundAssemblyController.running) return;
            require(soundAssemblyController.hasResult, "dry mix export failed");
            report.dry = {lufs: soundAssemblyController.integratedLufs, dbtp: soundAssemblyController.truePeakDbtp};
            reportJson = JSON.stringify({ok: true, facts: report});
            return;
        case 20:
            require(!backgroundDelivery || delivery.exporting,
                delivery.errorText || "the parallel stem delivery stopped before playback completed");
            if (backgroundDelivery && player.firstDeviceReadWallMillis() && report.exportProgressAtDevice === undefined)
                report.exportProgressAtDevice = delivery.progress;
            if (!player.firstDeviceReadWallMillis() || player.position < end) return;
            require(player.firstDeviceReadStartFrame() === cue * 48, "long project started at the wrong frame");
            report.device = player.finishAuditionContinuityCheck();
            report.firstDeviceFrame = player.firstDeviceReadStartFrame();
            report.firstDeviceMillis = player.firstDeviceReadWallMillis() - pressedAt;
            report.monitor = copyReading(player.assemblyLoudness);
            require(monitorEnabled ? Number.isFinite(report.monitor.shortTermLufs)
                : !report.monitor.measuredFrames, "wrong long-project metering state");
            report.blocks = player.assemblyColdPlaybackTrace();
            require(report.blocks.length > 0 && report.blocks[0].firstFrame === cue * 48,
                "missing cold-play producer trace");
            require(report.device.max_frame_delta === 0 && report.device.first_assembly_frame === cue * 48
                && report.device.assembly_end_frame >= end * 48, "the long playback cursor jumped");
            if (sustained) {
                report.exportProgressAfter30Seconds = backgroundDelivery ? delivery.progress : undefined;
                report.seeks = [];
                stage = 23;
                return;
            }
            finishLongPlayback();
            return;
        case 21:
            if (assembly.deliveryDialog.visible) return;
            report.exportProgressStart = delivery.progress;
            play();
            stage = 20;
            return;
        case 22:
            if (delivery.exporting || delivery.running) return;
            require(!delivery.hasResult && !delivery.errorText,
                delivery.errorText || "the timing probe published a cancelled stem package");
            reportJson = JSON.stringify({ok: true, facts: report});
            return;
        case 23: {
            require(player.playing && (!backgroundDelivery || delivery.exporting), "the seek burst lost active playback or delivery");
            const target = seekTargets[seekIndex++];
            const last = seekIndex === seekTargets.length;
            if (last) {
                player.armFirstDeviceReadTiming(target * 48);
                lastSeekAt = Date.now();
            }
            const submitted = player.sourceGainObservationMicros();
            assembly.seekTo(target);
            if (last)
                player.armAuditionContinuityCheck(target * 48);
            report.seeks.push({target, displayed: assembly.playheadMillis, submitted,
                commandMicros: player.sourceGainObservationMicros() - submitted});
            if (last)
                stage = 24;
            return;
        }
        case 24:
            require(Date.now() - lastSeekAt < 15000, "the final seek did not reach the output device");
            require(!backgroundDelivery || delivery.exporting, "delivery stopped during the seek burst");
            if (!player.firstDeviceReadWallMillis() || player.position < lastSeek + 1000) return;
            report.finalSeek = {frame: player.firstDeviceReadStartFrame(), millis: player.firstDeviceReadWallMillis() - lastSeekAt,
                device: player.finishAuditionContinuityCheck()};
            require(report.seeks.every(seek => seek.displayed === seek.target) && report.finalSeek.frame === lastSeek * 48
                && report.finalSeek.device.first_assembly_frame === lastSeek * 48 && report.finalSeek.device.max_frame_delta === 0,
                "the seek burst played a superseded destination or skipped frames");
            finishLongPlayback();
            return;
        }
    }

    Timer {
        interval: 24
        repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                if (++smoke.ticks > 7500) throw new Error("Mix loudness validation timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.report});
            }
        }
    }
}
