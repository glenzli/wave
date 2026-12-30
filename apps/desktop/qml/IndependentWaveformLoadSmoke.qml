//! Measures native single-source import/edit readiness and checks waveform ownership during switches.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var editor
    required property string fixtureRoot
    required property bool rapidSwitch
    property string reportJson: ""
    property int phase: 0
    property double started: 0
    property double editMs: -1
    property double waveformMs: -1
    property double detailEventMs: -1
    property double zoomMs: 0
    property double previousFrame: 0
    property double largestFrameGapMs: 0
    property int largestTickCount: 0
    property bool editedBeforeWaveform: false
    property int heldCutMillis: -1
    property real heldCutX: 0
    property bool trimStartedOnOverview: false
    property int switches: 0
    property bool observedPending: false
    property double rapidEnded: 0
    property var signatures: ({})
    property var timings: []
    property var cuts: []
    property var displayedOverviews: ({})
    readonly property var names: ["late.mp4", "source-audit.m4a"]

    function require(condition: bool, message: string): void {
        if (!condition) throw new Error(message);
    }

    function select(name: string): void {
        const index = shell.assets.findIndex(asset => editor.fileName(asset.path) === name);
        require(index >= 0, "fixture was not imported: " + name);
        shell.chooseSource(index);
        require(editor.fileName(editor.asset.path) === name, "fixture selection failed: " + name);
    }

    function levelSignature(level): string {
        return JSON.stringify([level.samplesPerBucket, level.buckets, level.samples]);
    }

    function checkCurrent(): void {
        const name = editor.fileName(editor.asset.path);
        if (!editor.waveformReady) return;
        const sourceData = editor.timeline.waveformTrack.sourceData;
        require(sourceData !== null && sourceData !== undefined, "the native waveform did not receive the source");
        const levels = editorWaveform.inspectWaveform();
        require(levels.length > 0, "the selected source had no peaks");
        for (const level of levels) {
            const bucketMs = level.samplesPerBucket / 48;
            require(Math.abs(level.buckets * bucketMs - editor.asset.durationMillis) <= bucketMs + 2,
                "a waveform level covered the wrong source duration for " + name);
        }
        if (!editor.waveformDetailReady) {
            const leading = levels[0];
            require(leading.buckets <= 4096, "the first waveform exceeded the overview budget");
            displayedOverviews[name] = {size: leading.samplesPerBucket, signature: levelSignature(leading)};
            return;
        }
        const value = JSON.stringify([levels.length, ...JSON.parse(levelSignature(levels[0]))]);
        if (signatures[name]) require(signatures[name] === value, "waveform changed for " + name);
        signatures[name] = value;
        const overview = displayedOverviews[name];
        if (overview) {
            const matching = levels.find(level => level.samplesPerBucket === overview.size);
            require(matching && overview.signature === levelSignature(matching),
                "refining the waveform changed its overview peaks for " + name);
        }
    }

    function zoomAtCut(seed: int): int {
        const timeline = editor.timeline;
        const cut = seed % 6 === 3 ? timeline.sourceDurationMillis - 321
            : Math.round(timeline.sourceDurationMillis * (0.21 + (seed % 5) * 0.13)) + 37;
        timeline.fitAll();
        timeline.setZoomAround(timeline.timeToX(cut), timeline.maximumZoomFactor, true);
        require(timeline.zoomFactor > 1 && timeline.xToTime(timeline.timeToX(cut)) === cut,
            "zoom moved the cut point");
        return cut;
    }

    function findCanvas(item: Item, name: string): Item {
        if (item.objectName === name) return item;
        for (const child of item.children) {
            const found = findCanvas(child, name);
            if (found) return found;
        }
        return null;
    }

    function checkSegmentCanvases(): var {
        const timeline = editor.timeline;
        const draft = editor.adjustment;
        require(draft.setSegmentEnvelope(0, -250, 1750, 1850, 2, 1), "could not author a segment fade");
        timeline.setZoomAround(timeline.timeToX(860), timeline.maximumZoomFactor, true);
        const viewport = timeline.timeAxisWidth;
        const envelope = findCanvas(timeline, "sourceSegmentEnvelope0");
        require(envelope?.visible && envelope.width > 0 && envelope.width <= viewport + 1,
            "the authored envelope exceeded the canvas viewport");
        const envelopePixels = envelope.width;
        const segmentPixels = envelope.segmentPixels;
        require(segmentPixels > 20 * envelopePixels, "the envelope check did not exercise deep zoom");
        editor.undo();
        draft.setSelectionState(0, draft.sourceDurationMillis - 1000, 2);
        const hatch = findCanvas(timeline, "sourceHiddenSegmentHatch0");
        require(hatch?.visible && hatch.width > 0 && hatch.width <= viewport + 1,
            "hidden-segment hatching exceeded the canvas viewport");
        const hatchPixels = hatch.width;
        editor.undo();
        timeline.fitAll();
        return {viewport, segmentPixels, envelopePixels, hatchPixels};
    }

    function holdTrim(): void {
        const beginZoom = Date.now();
        heldCutMillis = zoomAtCut(phase);
        trimStartedOnOverview = !editor.waveformDetailReady;
        const timeline = editor.timeline;
        heldCutX = timeline.timeToX(heldCutMillis);
        timeline.previewTrimIn = true;
        timeline.trimPreviewMillis = timeline.xToTime(heldCutX);
        timeline.activeGesture = "trim";
        zoomMs = Date.now() - beginZoom;
    }

    function releaseTrim(name: string): void {
        const timeline = editor.timeline;
        require(timeline.xToTime(heldCutX) === heldCutMillis && timeline.shownTrimStart === heldCutMillis,
            "waveform refinement moved an active cut on " + name);
        timeline.finishTrim(true);
        require(editor.adjustment.trimStartMillis === heldCutMillis && editor.canUndo,
            "the zoomed trim did not commit at its previewed time");
        editor.undo();
        require(editor.adjustment.trimStartMillis === 0, "could not undo the zoomed trim");
        timeline.fitAll();
        cuts.push({name, cutMillis: heldCutMillis, startedOnOverview: trimStartedOnOverview});
        heldCutMillis = -1;
    }

    function begin(): void {
        started = Date.now();
        editMs = -1;
        waveformMs = -1;
        detailEventMs = -1;
        zoomMs = 0;
        previousFrame = started;
        largestFrameGapMs = 0;
        largestTickCount = editor.timeline.tickCount;
        editedBeforeWaveform = false;
        const name = names[phase % 2];
        if (phase < 2) shell.importAudioFiles(["file://" + fixtureRoot + "/" + name]);
        else select(name);
    }

    function readyToEdit(name: string): bool {
        return !independentEditor.busy && editor.visible && editor.enabled && editor.hasAsset
            && editor.fileName(editor.asset.path) === name && editor.adjustment.sourceDurationMillis > 240
            && editor.adjustment.trimEndMillis === editor.asset.durationMillis;
    }

    function step(): void {
        if (!shell.ready) return;
        if (phase < 4) {
            if (!started) { begin(); return; }
            const name = names[phase % 2];
            if (!readyToEdit(name)) return;
            const elapsed = Date.now() - started;
            if (waveformMs < 0 && editor.waveformReady) waveformMs = elapsed;
            if (editMs < 0) {
                editor.adjustment.setTrimRange(240, editor.adjustment.sourceDurationMillis);
                require(editor.adjustment.trimStartMillis === 240 && editor.canUndo, "could not trim " + name);
                editMs = Date.now() - started;
                editedBeforeWaveform = waveformMs < 0;
                editor.undo();
                require(editor.adjustment.trimStartMillis === 0, "could not undo trim on " + name);
            }
            if (waveformMs < 0) return;
            checkCurrent();
            if (rapidSwitch && phase === 1 && !editor.waveformDetailReady) {
                observedPending = true;
                zoomAtCut(phase);
                phase = 4;
                return;
            }
            if (heldCutMillis < 0) holdTrim();
            if (!editor.waveformDetailReady) return;
            releaseTrim(name);
            timings.push({name, warm: phase >= 2, editMs, waveformMs, detailMs: elapsed,
                detailEventMs, zoomMs, largestTickCount, largestFrameGapMs, editedBeforeWaveform});
            phase++;
            started = 0;
            if (phase < 4) return;
            require(!rapidSwitch, "did not exercise a cold waveform during rapid switching");
            reportJson = JSON.stringify({ok: true, timings, signatures, cuts, displayedOverviews,
                canvasBounds: checkSegmentCanvases()});
            return;
        }
        checkCurrent();
        if (switches < 17) {
            select(names[switches++ % 2]);
            zoomAtCut(switches);
            checkCurrent();
            return;
        }
        if (!rapidEnded) rapidEnded = Date.now();
        if (Date.now() - rapidEnded < 450 || !editor.waveformDetailReady) return;
        require(editor.fileName(editor.asset.path) === names[0] && signatures[names[0]],
            "the final video selection did not keep its waveform");
        select(names[1]);
        holdTrim();
        phase = 5;
    }

    Connections {
        target: smoke.editor
        enabled: smoke.fixtureRoot.length > 0 && smoke.started > 0
        function onWaveformDetailReadyChanged(): void {
            if (smoke.editor.waveformDetailReady) smoke.detailEventMs = Date.now() - smoke.started;
        }
    }

    Connections {
        target: smoke.editor.timeline
        enabled: smoke.fixtureRoot.length > 0 && smoke.started > 0
        function onTickCountChanged(): void {
            smoke.largestTickCount = Math.max(smoke.largestTickCount, smoke.editor.timeline.tickCount);
        }
    }

    FrameAnimation {
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try {
                if (smoke.started) {
                    const now = Date.now();
                    smoke.largestFrameGapMs = Math.max(smoke.largestFrameGapMs, now - smoke.previousFrame);
                    smoke.previousFrame = now;
                }
                smoke.require(!independentEditor.errorText, independentEditor.errorText);
                if (smoke.phase === 5) {
                    smoke.checkCurrent();
                    if (smoke.editor.waveformDetailReady) {
                        smoke.releaseTrim(smoke.names[1]);
                        smoke.reportJson = JSON.stringify({ok: true, switches: smoke.switches,
                            observedPending: smoke.observedPending, signatures: smoke.signatures,
                            cuts: smoke.cuts, displayedOverviews: smoke.displayedOverviews});
                    }
                } else smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, phase: smoke.phase, error: String(error),
                    timings: smoke.timings, switches: smoke.switches});
            }
        }
    }
}
