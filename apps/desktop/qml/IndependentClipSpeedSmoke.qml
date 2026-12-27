//! Synthetic, opt-in exercise of the packaged clip speed dialog and mixer.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property var dialog
    required property string fixtureRoot
    required property string phase
    property int stage: 0
    property string reportJson: ""
    property var facts: ({})
    property string clipId: ""
    property string originalAsset: ""
    property string untouchedTrack: ""
    readonly property bool reopen: phase.endsWith("reopen")
    readonly property int speed: phase.includes("slow") ? 75 : 125
    readonly property int expectedDuration: Math.round(3000 * 100 / speed)

    function require(condition, message) {
        if (!condition)
            throw new Error(message);
    }

    function url(name) { return "file://" + fixtureRoot + "/" + name; }

    function checkCandidate(clip) {
        require(clip.sourceStartMillis === 0 && clip.sourceEndMillis === expectedDuration && clip.timelineStartMillis === 500,
            "speed take has an incorrect source or timeline range");
        require(clip.fadeInMillis === Math.round(100 * expectedDuration / 3000), "speed take lost its scaled fade");
    }

    function step() {
        require(!clipSpeedController.errorText && !soundAssemblyController.errorText && !independentEditor.errorText,
            clipSpeedController.errorText || soundAssemblyController.errorText || independentEditor.errorText);
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy || shell.assets.length < 2)
                return;
            shell.showMultitrack();
            if (!assembly.hasDocument)
                return;
            if (reopen) {
                let saved = null;
                for (const track of assembly.tracks) {
                    saved = track.clips.find(clip => clip.timelineStartMillis === 500);
                    if (saved) break;
                }
                require(saved, "saved clip was not reopened");
                checkCandidate(saved);
                facts.assetId = saved.assetId;
                facts.reopened = true;
                stage = 6;
                return;
            }
            const toneTrack = assembly.tracks.findIndex(track => track.clips[0].sourceEndMillis >= 4000);
            require(toneTrack >= 0 && assembly.tracks.length === 2, "synthetic two-track fixture did not load");
            clipId = assembly.tracks[toneTrack].clips[0].id;
            originalAsset = assembly.tracks[toneTrack].clips[0].assetId;
            assembly.mutate(next => {
                next.tracks[1 - toneTrack].clips[0].timelineStartMillis = 4600;
                const clip = next.tracks[toneTrack].clips[0];
                clip.timelineStartMillis = 500;
                clip.sourceStartMillis = 500;
                clip.sourceEndMillis = 3500;
                clip.fadeInMillis = 100;
            });
            untouchedTrack = JSON.stringify(assembly.tracks[1 - toneTrack]);
            assembly.selectClip(toneTrack, clipId);
            require(shell.flushDrafts(), "could not save the input revision");
            assembly.clipSpeedRequested();
            require(dialog.visible, "the clip inspector could not open the speed dialog");
            dialog.speedPercent = speed;
            dialog.audition();
            stage = 1;
            break;
        case 1:
            if (!materialPlayer.playing || materialPlayer.position < 150)
                return;
            facts.auditionDeviceAdvancedMillis = materialPlayer.position;
            require(assembly.clipById(clipId).assetId === originalAsset, "audition changed the saved clip");
            dialog.apply();
            stage = 2;
            break;
        case 2:
            if (dialog.visible || clipSpeedController.busy)
                return;
            const changed = assembly.clipById(clipId);
            checkCandidate(changed);
            require(changed.assetId !== originalAsset, "speed take replaced the original media bytes");
            require(assembly.tracks.some(track => JSON.stringify(track) === untouchedTrack), "a different track changed");
            facts.assetId = changed.assetId;
            facts.originalAssetId = originalAsset;
            assembly.undo();
            const restored = assembly.clipById(clipId);
            require(restored.assetId === originalAsset && restored.sourceStartMillis === 500 && restored.sourceEndMillis === 3500,
                "one undo did not restore the original clip");
            assembly.redo();
            require(assembly.clipById(clipId).assetId === facts.assetId && shell.flushDrafts(), "redo did not recover the take");
            facts.singleUndoRedo = true;
            independentEditor.saveProject(url("Clip speed.wave"));
            stage = 3;
            break;
        case 3:
            if (!independentEditor.busy)
                stage = 6;
            break;
        case 6:
            soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
            soundAssemblyController.exportAssembly(assembly.document, url(reopen ? "Reopened mix.wav" : "Adopted mix.wav"));
            stage = 7;
            break;
        case 7:
            if (!soundAssemblyController.running) {
                require(soundAssemblyController.hasResult, "speed mix export failed");
                facts.speedPercent = speed;
                facts.clipDurationMillis = expectedDuration;
                reportJson = JSON.stringify({ok: true, facts: facts});
            }
            break;
        }
    }

    Timer {
        interval: 50
        repeat: true
        running: !!smoke.fixtureRoot && !smoke.reportJson
        onTriggered: {
            try {
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error)});
            }
        }
    }
}
