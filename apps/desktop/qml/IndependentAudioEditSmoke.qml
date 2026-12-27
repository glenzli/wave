//! Native acceptance QA with actual local Infer Runtime candidates.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var editor
    required property var assembly
    required property var repairDialog
    required property string fixtureRoot
    required property string kind
    required property bool reopening
    property int stage: 0
    property int ticks: 0
    property int auditionIndex: 0
    property string reportJson: ""
    property var facts: ({})
    property string originalAssembly: ""
    property int priorUndo: 0
    property int targetTrackIndex: 0
    readonly property bool timeline: kind !== "denoise"
    readonly property int duration: 3000
    function require(value, message) {
        if (!value)
            throw new Error(message);
    }
    function step(): void {
        switch (stage) {
        case 0:
            if (independentEditor.busy || !shell.assets.length)
                return;
            if (reopening) {
                const processed = shell.assets.filter(source => (source.sourceDisclosure.sources || []).some(s => s.audioEdit));
                require(processed.length === (kind === "separate_vocals" ? 2 : 1), "processed sources not restored");
                if (timeline) {
                    shell.showMultitrack();
                    require(assembly.hasDocument && assembly.tracks.length === (kind === "separate_vocals" ? 3 : 2), "timeline not restored");
                    require(assembly.tracks.some(track => track.clips.some(c => processed.some(a => a.id === c.assetId))), "processed clip missing");
                }
                facts.sourceCount = processed.length;
                facts.reopened = true;
                reportJson = JSON.stringify({
                    ok: true,
                    facts: facts
                });
                return;
            }
            shell.chooseSource(0);
            if (timeline) {
                // A real saved processing revision exercises linear-source
                // preparation, including a source trim before the clip range.
                const index = shell.assets.findIndex(asset => Number(asset.durationMillis) > 5000);
                require(index >= 0, "missing long test source");
                shell.chooseSource(index);
            }
            stage = 1;
            break;
        case 1:
            if (!editor.hasAsset)
                return;
            if (timeline) {
                require(Number(editor.asset.durationMillis) > 5000, "wrong test source");
                editor.adjustment.setTrimRange(100, Number(editor.asset.durationMillis));
                editor.adjustment.setGain(-100);
                require(shell.flushDrafts(), "could not save pinned adjustment");
                shell.showMultitrack();
                require(assembly.hasDocument && assembly.tracks.length === 2, "assembly fixture unavailable");
                // Source ordering is based on actual catalog ordering, not
                // argument order. Pick the longer speech fixture.
                targetTrackIndex = assembly.tracks.findIndex(track => track.clips.some(c => c.sourceEndMillis - c.sourceStartMillis > duration + 1000));
                require(targetTrackIndex >= 0, "speech fixture unavailable");
                assembly.selectClip(targetTrackIndex, assembly.tracks[targetTrackIndex].clips[0].id);
                require(assembly.selectedClip.adjustmentRevisionId > 0, "clip is not pinned to a processed source");
                originalAssembly = assembly.authoredJson(assembly.document);
                priorUndo = assembly.undoStack.length;
            }
            facts.originalSourceCount = shell.assets.length;
            const start = timeline ? 1000 : 500;
            if (timeline) {
                assembly.selectTimeRange(start, start + duration);
                require(shell.openAudioRepair(kind), "could not open repair for the timeline selection");
            } else {
                require(repairDialog.present(kind, start, start + duration), "native audio repair dialog unavailable");
            }
            require(repairDialog.validRange, "selection not valid");
            require(repairDialog.start === start && repairDialog.end === start + duration, "repair opened with a different range");
            repairDialog.generate();
            stage = 2;
            break;
        case 2:
            if (waveAudioEdit.running)
                return;
            require(!waveAudioEdit.error, waveAudioEdit.error);
            const result = repairDialog.details;
            require(result.artifacts.length === (kind === "separate_vocals" ? 2 : 1), "candidate count differs");
            require(result.geometry.frames === duration * 48 && result.geometry.sample_rate_hz === 48000 && result.geometry.channels === 2, "incorrect candidate time geometry");
            require(result.runtime.job.app_id === "wave" && result.runtime.job.state === "succeeded", "not a real Wave Runtime job");
            require(result.runtime.job.constraints.placement === "local_only" && result.runtime.job.constraints.max_cost_usd === 0 && result.runtime.job.constraints.fallback === "none", "local execution constraints absent");
            require(shell.assets.length === facts.originalSourceCount, "candidate entered the project before review");
            facts.execution = result;
            auditionIndex = 0;
            repairDialog.audition(result.input_path);
            stage = 3;
            break;
        case 3:
            {
                require(!materialPlayer.errorText, materialPlayer.errorText);
                if (!repairDialog.heard.original)
                    return;
                const candidates = repairDialog.artifacts;
                if (!repairDialog.heard[candidates[auditionIndex].role] && repairDialog.activePath !== candidates[auditionIndex].path) {
                    repairDialog.audition(candidates[auditionIndex].path);
                    require(repairDialog.auditionStartMillis > 0, "switching takes restarted the selection");
                    facts.comparisonPositionMillis = repairDialog.auditionStartMillis;
                    return;
                }
                if (!repairDialog.heard[candidates[auditionIndex].role])
                    return;
                materialPlayer.stop();
                ++auditionIndex;
                if (auditionIndex < candidates.length) {
                    repairDialog.audition(candidates[auditionIndex].path);
                    return;
                }
                require(repairDialog.reviewed, "all candidates must be auditioned");
                facts.reviewed = true;
                repairDialog.commit();
                stage = 4;
                break;
            }
        case 4:
            if (waveAudioEdit.accepting)
                return;
            require(!waveAudioEdit.error, waveAudioEdit.error);
            require(!repairDialog.visible, "candidate not adopted");
            require(shell.assets.length === facts.originalSourceCount + (kind === "separate_vocals" ? 2 : 1), "audio source admission failed");
            if (timeline) {
                require(assembly.tracks.length === (kind === "separate_vocals" ? 3 : 2), "incorrect arrangement track count");
                const applied = assembly.authoredJson(assembly.document);
                const old = JSON.parse(originalAssembly);
                const revised = JSON.parse(applied);
                const other = old.tracks.find((t, i) => i !== targetTrackIndex);
                require(JSON.stringify(other) === JSON.stringify(revised.tracks.find(t => t.id === other.id)), "unrelated track changed");
                require(assembly.durationMillis === Math.max(...old.tracks.map(t => Math.max(...t.clips.map(c => c.timelineStartMillis + c.sourceEndMillis - c.sourceStartMillis)))), "timeline duration changed");
                require(assembly.undoStack.length === priorUndo + 1, "not a single undo");
                assembly.undo();
                require(assembly.authoredJson(assembly.document) === originalAssembly, "timeline undo failed");
                assembly.redo();
                require(assembly.authoredJson(assembly.document) === applied, "timeline redo failed");
                facts.singleUndo = true;
            }
            const processed = shell.assets.filter(source => (source.sourceDisclosure.sources || []).some(s => s.audioEdit));
            require(processed.length === (kind === "separate_vocals" ? 2 : 1), "source disclosure receipt missing");
            facts.sources = processed.map(source => ({
                        id: source.id,
                        sourceDisclosure: source.sourceDisclosure
                    }));
            require(shell.flushDrafts(), "project checkpoint failed");
            independentEditor.saveProject("file://" + fixtureRoot + "/processed.wave");
            stage = 5;
            break;
        case 5:
            if (independentEditor.busy)
                return;
            require(!independentEditor.errorText, independentEditor.errorText);
            reportJson = JSON.stringify({
                ok: true,
                facts: facts
            });
            break;
        }
    }
    Timer {
        interval: 200
        repeat: true
        running: smoke.kind.length > 0 && smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                if (++smoke.ticks > 1200)
                    throw new Error("local audio edit timed out");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({
                    ok: false,
                    error: String(error),
                    stage: smoke.stage,
                    facts: smoke.facts
                });
            }
        }
    }
}
