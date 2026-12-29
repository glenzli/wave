//! Opt-in validation using the production editor, mixer and portable project paths.
pragma ComponentBehavior: Bound

import QtQuick
import "SoundAssemblyEditing.js" as Editing

Item {
    id: smoke
    required property var shell
    required property var assembly
    required property var savePicker
    required property string fixtureRoot
    required property string phase

    property int stage: 100
    property string reportJson: ""
    property var facts: ({})
    property real phaseStart: Number(waveDebugLaunchMillis) || Date.now()
    property real started: 0
    property real saveStarted: 0
    property real firstPlayWall: 0
    property real firstPlayPosition: 0
    property real firstMeterAt: 0
    property real firstDeviceReadAt: 0
    property real mixPreparedAt: 0
    property real sampledDialoguePeak: -90
    property bool warmPlayback: false
    property string originalProjectPath: ""
    readonly property var sampleStarts: coldJump ? [0] : coldTail ? [2684000, 12000, 1356000] : [12000, 1356000, 2684000]
    property int sampleIndex: 0
    property var playbackMetrics: []
    property int liveSeekIndex: 0
    property var liveSeekMetrics: []
    property bool liveSeekContinuityArmed: false
    readonly property bool denoiseCache: phase === "interview-source-denoise-cache"
    readonly property bool checkSeekContinuity: codecSeek || denoiseCache
    readonly property var liveSeekTargets: checkSeekContinuity ? [2695998, 2670813, 2684013]
        : coldJump ? [2684000, 0] : [1356000, 2684000]
    readonly property bool coldJump: phase === "interview-transport-cold-jump"
    readonly property bool coldTailAtomic: phase === "interview-transport-tail-atomic"
    readonly property bool captureBuffering: phase === "interview-transport-tail-screenshot"
    readonly property bool coldTail: phase === "interview-transport-tail" || coldTailAtomic || captureBuffering
    readonly property bool rapidSeekZoomed: phase === "interview-transport-rapid-seek-zoomed"
    readonly property bool rapidSeek: phase === "interview-transport-rapid-seek" || rapidSeekZoomed
    readonly property bool proveEditedSound: phase === "interview-transport-edit-proof"
    readonly property bool codecSeek: phase === "interview-transport-codec-seek"
    readonly property bool seekBursts: phase === "interview-transport-seek-bursts"
    readonly property bool cancelAndEdit: phase === "interview-transport-cancel-edit" || proveEditedSound || codecSeek || seekBursts
    readonly property var intermediateCues: [2689225, 1356000, 2697750, 2683000]
    readonly property var burstDestinations: [2695998, 2670813, 2684013]
    property int burstIndex: 0
    property var burstCommands: []
    readonly property bool transportOnly: phase === "interview-transport" || coldJump || coldTail || rapidSeek || checkSeekContinuity
    readonly property bool saveWhilePlaying: phase === "interview-save-playing"
    readonly property bool reopenPlayingSave: phase === "interview-save-playing-reopen"
    readonly property int projectDuration: 2700000
    readonly property string title: "Community Workshop Interview"
    property bool watchingEditedPlayback: false
    property real lastEditedUiTick: 0
    property real editedUiStart: 0
    property real editedUiFirstTick: -1
    property real editedUiMaxGap: 0
    property real editedDeviceObservedAt: 0
    property var editedPreparationStages: []
    property var beforeEditedTransport: null
    readonly property var denoisePassNames: ["Original", "Reused", "Changed reduction", "Replacement"]
    property int denoisePass: 0
    property string denoiseClipId: ""
    property int originalDenoiseRevision: 0
    property var denoiseProbe: null

    Connections {
        target: smoke.assembly
        enabled: smoke.watchingEditedPlayback
        function onPlaybackPreparationStage(step: string): void {
            smoke.editedPreparationStages.push({step, millis: Date.now() - smoke.started});
        }
    }

    Timer {
        interval: 16
        repeat: true
        running: smoke.watchingEditedPlayback
        onTriggered: {
            const now = Date.now();
            if (smoke.editedUiFirstTick < 0)
                smoke.editedUiFirstTick = now - smoke.editedUiStart;
            smoke.editedUiMaxGap = Math.max(smoke.editedUiMaxGap, now - smoke.lastEditedUiTick);
            smoke.lastEditedUiTick = now;
        }
    }

    function require(condition, message) {
        if (!condition)
            throw new Error(message);
    }

    function url(name) { return "file://" + fixtureRoot + "/" + name; }

    function trackClip(original, start, source, length, fade) {
        return Object.assign({}, original, {
            id: backend.newAssemblyObjectId(), timelineStartMillis: start,
            sourceStartMillis: source, sourceEndMillis: source + length,
            fadeInMillis: fade, fadeOutMillis: fade
        });
    }

    function stageRawInterview() {
        require(shell.assets.length === 12, "the rehearsal requires twelve independent source files");
        const tracks = assembly.tracks.slice().sort((left, right) => left.name.localeCompare(right.name));
        require(tracks.length === 12 && tracks[0].name === "01 Host" && tracks[1].name === "02 Guest",
            "speech sources are missing or were renamed");
        tracks.forEach((track, index) => {
            const source = track.clips[0];
            const clips = [];
            if (index < 2) {
                for (let turn = index; turn < 90; turn += 2)
                    clips.push(trackClip(source, 2000 + turn * 30000, Math.floor(turn / 2) * 30000, 30000, 12));
            } else if (index === 3) {
                for (let turn = 0; turn < 90; ++turn)
                    clips.push(trackClip(source, 2000 + turn * 30000, 0, 30000, 90));
            } else {
                if (index === 2)
                    clips.push(trackClip(source, 0, 0, 2000, 18));
                const length = Math.min(source.sourceEndMillis - source.sourceStartMillis, 14000);
                for (let region = 0; region < 18; ++region) {
                    const offset = index === 2 ? 11000 : 2300 + index * 1471;
                    clips.push(trackClip(source, 2000 + region * 149000 + offset, 0, length, 80));
                }
            }
            tracks[index] = Object.assign({}, track, {clips: clips});
        });
        let left = 256;
        assembly.mutate(next => {
            next.name = title;
            next.tracks = tracks.map(track => {
                const clips = track.clips.slice(0, left);
                left -= clips.length;
                return Object.assign({}, track, {clips: clips});
            });
        });
        require(assembly.totalClipCount() === 256 && shell.flushDrafts(), "256-clip checkpoint failed");
        const crossing = Date.now();
        assembly.selectClip(0, assembly.tracks[0].clips[0].id);
        assembly.seekTo(16125);
        assembly.splitSelectedClip();
        require(assembly.totalClipCount() === 257 && shell.flushDrafts(), "split at the former 256-clip cap failed");
        facts.crossCapCheckpointMillis = Date.now() - crossing;
        assembly.undo();
        require(assembly.totalClipCount() === 256, "undo at the previous capacity boundary failed");

        const rough = Date.now();
        assembly.mutate(next => next.tracks = tracks);
        const slate = assembly.tracks[2].clips[0];
        assembly.selectClip(2, slate.id);
        assembly.rippleDelete(true);
        require(assembly.durationMillis === projectDuration && assembly.totalClipCount() > 300, "ripple did not close the two-second slate");
        require(assembly.tracks[0].clips[0].timelineStartMillis === 0, "ripple left the first question out of sync");
        assembly.selectClip(0, assembly.tracks[0].clips[0].id);
        assembly.setClipValue("fadeInMillis", 75);
        assembly.seekTo(1350000);
        assembly.addMarker(false);
        assembly.patchMarker(assembly.selectedMarkerId, "name", "Midpoint · guest repair check");

        const dialogue = assembly.addMixBus();
        const room = assembly.addMixBus();
        const effects = assembly.addMixBus();
        require(dialogue && room && effects, "could not create the three interview buses");
        assembly.mutate(next => {
            next.buses[0].name = "Dialogue";
            next.buses[0].inserts = [{kind: "high_pass", enabled: true, cutoffHertz: 80}];
            next.buses[1].name = "Ambience";
            next.buses[2].name = "Foley and transitions";
            next.tracks.forEach((track, index) => {
                track.outputBusId = index < 2 ? dialogue : index >= 3 && index <= 6 ? room : effects;
                track.gainCentibels = index < 2 ? -150 : index === 3 ? -600 : -1200;
            });
        });
        require(shell.flushDrafts(), "rough edit checkpoint failed");
        facts.roughEditAndCheckpointMillis = Date.now() - rough;
        facts.tracks = assembly.tracks.length;
        facts.clips = assembly.totalClipCount();
        facts.durationMillis = assembly.durationMillis;
        saveStarted = Date.now();
        independentEditor.saveProject(url("Interview rough cut.wave"));
        stage = 101;
    }

    function beginPlaybackSample() {
        assembly.clearTimeSelection();
        assembly.seekTo(sampleStarts[sampleIndex]);
        if (transportOnly)
            player.armFirstDeviceReadTiming();
        started = Date.now();
        firstMeterAt = 0;
        firstDeviceReadAt = 0;
        sampledDialoguePeak = -90;
        warmPlayback = assembly.previewCurrent;
        mixPreparedAt = warmPlayback ? started : 0;
        if (coldTailAtomic && !warmPlayback) {
            // Compare the same starting position using full cache admission.
            assembly.pendingPreviewJson = assembly.previewKey;
            assembly.previewStartMillis = sampleStarts[sampleIndex];
            soundAssemblyController.prepareRangePreview(assembly.document, 0, assembly.durationMillis);
        } else {
            assembly.togglePlayback();
        }
        stage = 104;
    }

    function finish() {
        reportJson = JSON.stringify({ok: true, facts: facts});
    }

    function timelineFocus() {
        return {track: assembly.tracks[assembly.selectedTrackIndex]?.id || "",
                clips: assembly.selectedClipIds.slice(), primary: assembly.selectedClipId,
                range: assembly.timeSelection, previewSelection: assembly.previewSelection,
                playhead: assembly.playheadMillis};
    }

    function stageProjectFocus() {
        const track = assembly.tracks[5];
        require(track.clips.length >= 2, "the focus test needs two clips on a non-default track");
        const clip = track.clips[Math.floor(track.clips.length / 2)];
        const second = track.clips[track.clips.indexOf(clip) - 1];
        assembly.selectClip(5, second.id, Qt.NoModifier, false);
        assembly.selectClip(5, clip.id, Qt.ShiftModifier, false);
        const start = clip.timelineStartMillis + 100;
        assembly.selectTimeRange(start, start + 900);
        assembly.seekTo(start + 412);
    }

    function checkUndoRange() {
        const end = assembly.durationMillis;
        const tailClips = [];
        for (let track = 0; track < assembly.tracks.length; ++track) {
            for (const clip of assembly.tracks[track].clips) {
                if (Editing.end(clip) > end - 5000) tailClips.push({track, id: clip.id});
            }
        }
        require(tailClips.length > 0, "the fixture has no material at its end");
        tailClips.forEach((clip, index) => assembly.selectClip(clip.track, clip.id, index ? Qt.ShiftModifier : Qt.NoModifier, false));
        assembly.selectTimeRange(end - 1200, end - 200);
        facts.beforeDelete = timelineFocus();
        assembly.deleteSelectedClip();
        require(assembly.durationMillis <= end - 5000 && !assembly.timeSelection, "deleting the tail did not invalidate the selection");
        assembly.undo();
        require(assembly.durationMillis === end && assembly.totalClipCount() === facts.clips, "undo lost tail clips");
        facts.afterUndo = timelineFocus();
        assembly.redo();
        require(assembly.durationMillis <= end - 5000 && !assembly.timeSelection, "redo restored a range outside the project");
        assembly.undo();
    }

    function findControl(item, name) {
        if (item.objectName === name) return item;
        for (const child of item.children || []) {
            const match = findControl(child, name);
            if (match) return match;
        }
        return null;
    }

    function exportFocus(name) {
        const range = assembly.timeSelection;
        require(range && range.end - range.start === 900, "the saved audition range is missing");
        soundAssemblyController.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
        soundAssemblyController.exportAssembly(assembly.document, url(name), range.start, range.end);
        stage = 145;
    }

    function rapidSeekTo(target) {
        const before = Date.now();
        assembly.seekTo(target);
        return {target, displayed: assembly.playheadMillis, scroll: assembly.scrollPosition, buffering: player.buffering,
            commandMillis: Date.now() - before};
    }

    function beginLiveSeek() {
        require(assembly.previewCurrent && player.playing, "live seek requires active playback");
        started = Date.now();
        liveSeekContinuityArmed = false;
        const target = liveSeekTargets[liveSeekIndex];
        if (transportOnly)
            player.armFirstDeviceReadTiming(target * 48);
        assembly.seekTo(target);
        stage = 112;
    }

    function dialoguePeakAt(position) {
        const name = Math.floor(position / 30000) % 2 === 0 ? "01 Host" : "02 Guest";
        const index = assembly.tracks.findIndex(track => track.name === name);
        const peak = player.assemblyTrackPeaks[index];
        return peak ? Math.max(peak.left, peak.right) : -90;
    }

    function continueAfterSample() {
        if (transportOnly && sampleIndex === sampleStarts.length - 1) {
            facts.playback = playbackMetrics;
            beginLiveSeek();
            return;
        }
        assembly.stopPlayback();
        if (++sampleIndex < sampleStarts.length) {
            beginPlaybackSample();
            return;
        }
        facts.playback = playbackMetrics;
        require(shell.flushDrafts(), "final mix checkpoint failed");
        saveStarted = Date.now();
        independentEditor.saveProject(url("Interview delivery.wave"));
        stage = 106;
    }

    function beginDenoisePass() {
        const clip = assembly.clipById(denoiseClipId);
        require(clip, "the guest clip was lost");
        denoiseProbe = {name: denoisePassNames[denoisePass], assetId: clip.assetId,
            pin: clip.adjustmentRevisionId};
        facts.denoiseInFlight = denoiseProbe;
        liveSeekIndex = 0;
        liveSeekMetrics = [];
        assembly.clearTimeSelection();
        assembly.seekTo(2684000);
        player.armFirstDeviceReadTiming();
        started = Date.now();
        // Submit a new preparation even when the stopped session can replay its old mix plan.
        assembly.preview();
        stage = 160;
    }

    function step() {
        const render = soundAssemblyController;
        if (stage !== 141)
            require(!independentEditor.errorText, independentEditor.errorText);
        if (stage !== 114 && stage !== 115)
            require(!render.errorText, render.errorText);
        switch (stage) {
        case 100:
            if (!shell.ready || independentEditor.busy || shell.assets.length < 12)
                return;
            facts.readyWallMillis = Date.now() - phaseStart;
            shell.showMultitrack();
            if (phase === "interview-prepare") {
                stageRawInterview();
                return;
            }
            require(assembly.tracks.length === 12 && assembly.totalClipCount() > 300 && assembly.durationMillis === projectDuration,
                "the long arrangement did not reopen");
            facts.tracks = assembly.tracks.length;
            facts.clips = assembly.totalClipCount();
            facts.durationMillis = assembly.durationMillis;
            if (denoiseCache) {
                require(facts.clips === 344, "the denoise probe needs the 344-clip interview");
                const guest = assembly.tracks.findIndex(track => track.name === "02 Guest");
                const clip = assembly.tracks[guest]?.clips.find(item => item.timelineStartMillis === 2670000);
                require(clip && clip.adjustmentRevisionId > 0, "the guest is missing a pinned restoration");
                denoiseClipId = clip.id;
                originalDenoiseRevision = clip.adjustmentRevisionId;
                facts.denoisePasses = [];
                assembly.selectClip(guest, denoiseClipId);
                assembly.setClipValue("gainCentibels", -375);
                beginDenoisePass();
                return;
            }
            if (phase === "interview-studio-layout") {
                require(facts.clips === 344, "the 344-clip interview is required");
                Theme.mode = Theme.AppearanceMode.Dark;
                shell.width = shell.minimumWidth;
                shell.height = shell.minimumHeight;
                shell.assistantVisible = true;
                const track = assembly.tracks[1];
                const clip = track.clips.find(clip => clip.timelineStartMillis <= 2682000 && Editing.end(clip) >= 2684000);
                require(clip, "the Guest clip covering the layout fixture is missing");
                assembly.selectClip(1, clip.id);
                assembly.selectTimeRange(2682000, 2684000);
                stage = 150;
                return;
            }
            if (saveWhilePlaying) {
                assembly.seekTo(1356000);
                assembly.addMarker(false);
                assembly.patchMarker(assembly.selectedMarkerId, "name", "Saved during playback");
                assembly.preview();
                stage = 120;
                return;
            }
            if (reopenPlayingSave) {
                require(assembly.markers.some(marker => marker.name === "Saved during playback"
                    && marker.startMillis === 1356000), "the playback save lost a timeline marker");
                render.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
                started = Date.now();
                render.exportAssembly(assembly.document, url("Saved section.wav"), 1356000, 1362000);
                stage = 110;
                return;
            }
            require(waveAssistant.exchanges.some(entry => entry.resolution === "applied" && entry.proposal && entry.proposal.timeline_plan),
                "adopted AI timeline proposal did not reopen");
            if (phase === "interview-project-view-save" || phase === "interview-project-view-crash") {
                if (phase === "interview-project-view-save") checkUndoRange();
                assembly.seekTo(2520000);
                assembly.addMarker(false);
                assembly.patchMarker(assembly.selectedMarkerId, "name", "Project view checkpoint");
                assembly.setBusValue(0, "gainCentibels", -425);
                stageProjectFocus();
                facts.requested = timelineFocus();
                if (phase === "interview-project-view-crash") {
                    stage = 140;
                } else {
                    require(shell.saveProject(true) && savePicker.visible, "the editor could not open Save As");
                    originalProjectPath = independentEditor.projectPath;
                    shell.closeAfterSave = true;
                    savePicker.reject();
                    stage = 143;
                }
                return;
            }
            if (phase === "interview-project-view-open" || phase === "interview-project-view-resume") {
                require(assembly.markers.some(marker => marker.name === "Project view checkpoint" && marker.startMillis === 2520000)
                    && assembly.buses[0].gainCentibels === -425, "the marker or bus edit was lost");
                facts.restored = timelineFocus();
                if (phase.endsWith("resume")) require(!independentEditor.projectPath, "the recovered copy could overwrite the original");
                if (assembly.timeSelection && phase.endsWith("open")) {
                    exportFocus("Reopened selection.wav");
                    return;
                }
                finish();
                return;
            }
            if (phase === "interview-project-view-other") {
                require(!assembly.markers.some(marker => marker.name === "Project view checkpoint"), "another project inherited the manual edit");
                facts.restored = timelineFocus();
                finish();
                return;
            }
            if (phase === "interview-crash") {
                assembly.seekTo(2520000);
                assembly.addMarker(false);
                assembly.patchMarker(assembly.selectedMarkerId, "name", "Recovery checkpoint " + Date.now());
                assembly.setBusValue(0, "gainCentibels", -425);
                stage = 111;
                return;
            }
            if (phase === "interview-resume") {
                require(assembly.markers.some(marker => marker.name.startsWith("Recovery checkpoint ") && marker.startMillis === 2520000)
                    && assembly.buses[0].gainCentibels === -425, "recovery lost last checkpointed marker or bus fader");
                facts.recovered = true;
                saveStarted = Date.now();
                independentEditor.saveProject(url("Interview recovered.wave"));
                stage = 101;
                return;
            }
            if (phase === "interview-reopen") {
                require(assembly.buses[0].gainCentibels === -100 && assembly.buses[1].gainCentibels === -250,
                    "final mix faders did not reopen");
                render.exportOptions = {format: "flac24", sampleRate: 48000, channels: 2};
                started = Date.now();
                render.exportAssembly(assembly.document, url("Interview reopened master.flac"));
                stage = 110;
                return;
            }
            if (phase === "interview-transport-edit-reopen") {
                const guest = assembly.tracks.find(track => track.name === "02 Guest");
                const clip = guest?.clips.find(item => item.timelineStartMillis === 2670000);
                require(clip?.gainCentibels === -375, "the edited tail gain did not reopen");
                facts.reopenedEditedRevision = assembly.document.revisionId;
                render.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
                render.exportAssembly(assembly.document, url("Reopened tail.wav"), 2669000, 2690000);
                stage = 148;
                return;
            }
            if (phase === "interview-storage") {
                render.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
                started = Date.now();
                render.exportAssembly(assembly.document, url("limited/Interview master.wav"));
                stage = 114;
                return;
            }
            require(transportOnly || cancelAndEdit || phase === "interview-deliver", "unknown interview check phase");
            if (cancelAndEdit) {
                assembly.seekTo(2684000);
                player.armFirstDeviceReadTiming();
                assembly.togglePlayback();
                started = Date.now();
                stage = 134;
                return;
            }
            if (transportOnly)
                require(facts.clips === 344, "transport benchmark must use the saved 344-clip interview");
            if (rapidSeek) {
                assembly.clearTimeSelection();
                assembly.seekTo(2684000);
                player.armFirstDeviceReadTiming();
                assembly.togglePlayback();
                started = Date.now();
                stage = 130;
                return;
            }
            beginPlaybackSample();
            break;
        case 150: {
            const dock = findControl(shell.contentItem, "waveAssistantSidebar");
            const scope = dock && findControl(dock, "segmentedChoice-1");
            require(scope?.visible, "selection scope is hidden at the minimum window size");
            const dockRight = dock.mapToItem(shell.contentItem, dock.width, 0).x;
            if (Math.abs(dockRight - shell.width) > 2
                || assembly.laneViewportWidth > shell.width - dock.width - assembly.trackHeaderWidth + 2) return;
            scope.clicked();
            const locate = findControl(dock, "revealAssistantSelection");
            require(locate?.visible && locate.enabled, "the conversation cannot locate the long-project range");
            locate.clicked();
            stage = 151;
            return;
        }
        case 151: {
            const start = assembly.laneXAtTime(assembly.selectedTimeRange.start) - assembly.scrollPosition;
            const end = assembly.laneXAtTime(assembly.selectedTimeRange.end) - assembly.scrollPosition;
            require(start >= 0 && end <= assembly.laneViewportWidth && assembly.laneViewportWidth >= 640,
                "the linked range or editing canvas is outside the visible timeline");
            const exportButton = findControl(shell.header, "exportAudioButton");
            const play = findControl(assembly, "assemblyPreviewButton");
            require(exportButton?.visible && exportButton.showLabel && play?.visible && play.primary,
                "the primary play or delivery action is missing");
            facts.studioLayout = {windowWidth: shell.width, windowHeight: shell.height,
                timelineWidth: assembly.laneViewportWidth, visibleSelection: [start, end],
                dark: Theme.effectiveDark};
            shell.independentSmokeCapturePath = fixtureRoot + "/studio-interview.png";
            stage = 152;
            return;
        }
        case 152:
            if (shell.independentSmokeCapturePath) return;
            require(shell.independentSmokeCaptureSucceeded, "the studio screenshot could not be captured");
            finish();
            return;
        case 160:
            require(Date.now() - started < 120000 && !player.errorText,
                "the denoised preview did not reach the device");
            if (!player.firstDeviceReadWallMillis()) return;
            denoiseProbe.firstDeviceReadMillis = player.firstDeviceReadWallMillis() - started;
            denoiseProbe.firstDeviceFrame = player.firstDeviceReadStartFrame();
            require(denoiseProbe.firstDeviceFrame === 2684000 * 48, "the restored source played at the wrong frame");
            if (player.position < 2684150) return;
            beginLiveSeek();
            return;
        case 161: {
            require(Date.now() - started < 120000, "denoise preparation did not finish");
            if (render.running) return;
            denoiseProbe.reusedSources = render.reusedSourceCount;
            denoiseProbe.sourceCount = new Set(assembly.document.clipSources.map(source =>
                JSON.stringify([source.path, source.adjustmentRevisionId]))).size;
            denoiseProbe.seeks = liveSeekMetrics;
            if (denoisePass === 1)
                require(denoiseProbe.reusedSources > facts.denoisePasses[0].reusedSources,
                    "the replay did not reuse prepared sources");
            facts.denoisePasses.push(denoiseProbe);
            delete facts.denoiseInFlight;
            assembly.stopTransport();
            render.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
            render.exportAssembly(assembly.document, url(denoiseProbe.name + ".wav"), 2669000, 2690000);
            stage = 162;
            return;
        }
        case 162:
            if (render.running) return;
            require(render.hasResult, "the denoised mix could not be exported");
            if (denoisePass !== 1)
                shell.saveProjectTo(url(denoiseProbe.name + ".wave"));
            stage = 163;
            return;
        case 163:
            if (independentEditor.busy) return;
            if (++denoisePass === 1) {
                beginDenoisePass();
            } else if (denoisePass === 2) {
                assembly.selectClip(assembly.tracks.findIndex(track => track.name === "02 Guest"), denoiseClipId);
                assembly.openClipEditor();
                stage = 164;
            } else if (denoisePass === 3) {
                const replacement = shell.assets.find(asset => asset.path.endsWith("/Replacement Guest.wav"));
                require(replacement?.noiseReductionEnabled, "the replacement source is missing its restoration");
                assembly.mutate(next => {
                    const clip = next.tracks.find(track => track.name === "02 Guest").clips.find(item => item.id === denoiseClipId);
                    clip.assetId = replacement.id;
                    clip.adjustmentRevisionId = replacement.adjustmentRevision;
                });
                beginDenoisePass();
            } else {
                finish();
            }
            return;
        case 164: {
            const editor = shell.header.activeEditor;
            require(shell.clipId === denoiseClipId && editor.adjustment?.noiseReductionEnabled,
                "the waveform editor did not load the pinned noise reduction");
            editor.adjustment.setRestorationParameter("noiseReduction", 1700);
            editor.adjustment.setRestorationParameter("noiseSensitivity", 83);
            editor.adjustment.setRestorationParameter("noiseSmoothing", 120);
            editor.save();
            stage = 165;
            return;
        }
        case 165: {
            const source = assembly.document.clipSources.find(item => item.clipId === denoiseClipId);
            require(source?.adjustmentRevisionId > originalDenoiseRevision && source.noiseReductionCentibels === 1700,
                "the new noise reduction revision did not reach the timeline");
            shell.showMultitrack();
            beginDenoisePass();
            return;
        }
        case 140:
            return; // The driver terminates this window after the recovery checkpoint reaches disk.
        case 141: {
            if (independentEditor.busy) return;
            const status = findControl(shell.contentItem, "independentEditorStatus");
            require(independentEditor.errorText.length > 0 && status?.visible && status.text === independentEditor.errorText,
                "save failure was not visible in the editor");
            require(shell.projectDirty && !shell.closeAfterSave && independentEditor.projectPath === originalProjectPath,
                "save failure lost the draft, changed the target, or left a close pending");
            require(JSON.stringify(timelineFocus()) === JSON.stringify(facts.requested), "save failure moved the editing focus");
            facts.saveFailure = status.text;
            started = Date.now();
            // Supply the selected path to the same handler as the native chooser.
            shell.saveProjectTo(url("Project view saved.wave"));
            stage = 142;
            return;
        }
        case 142:
            require(Date.now() - started < 30000, "Save As retry did not finish: " + independentEditor.projectPath + ", dirty=" + shell.projectDirty);
            if (independentEditor.busy || !independentEditor.projectPath.endsWith("/Project view saved.wave") || shell.projectDirty) return;
            exportFocus("Saved selection.wav");
            return;
        case 143:
            if (savePicker.visible) return;
            require(!shell.closeAfterSave && shell.projectDirty && independentEditor.projectPath === originalProjectPath,
                "cancelling Save As lost edits or left the close pending");
            require(JSON.stringify(timelineFocus()) === JSON.stringify(facts.requested), "cancelling Save As moved the editing focus");
            facts.cancelledSaveAs = true;
            // The destination becomes unusable after it has been chosen.
            shell.closeAfterSave = true;
            shell.saveProjectTo(url("blocked.wave"));
            stage = 141;
            return;
        case 145:
            if (render.running) return;
            require(render.hasResult && render.outputPath.endsWith(" selection.wav"), "the restored selection could not be exported");
            finish();
            return;
        case 130:
            require(Date.now() - started < 12000, "the native playback stream was never activated");
            if (!player.active)
                return;
            if (rapidSeekZoomed)
                assembly.zoomBy(5 / assembly.pixelsPerSecond);
            facts.coldWasWaitingForAudio = !player.firstDeviceReadWallMillis();
            require(facts.coldWasWaitingForAudio, "the initial buffer must still be pending for this scenario");
            facts.scrollBeforeBurst = assembly.scrollPosition;
            started = Date.now();
            facts.whileBuffering = [450000, 2620000, 2100000, 1356000].map(rapidSeekTo);
            stage = 131;
            break;
        case 131:
            require(Date.now() - started < 15000, "Core Audio never read at the final cold target");
            if (!player.firstDeviceReadWallMillis())
                return;
            facts.coldFirstFrame = player.firstDeviceReadStartFrame();
            facts.finalColdSeekMillis = player.firstDeviceReadWallMillis() - started;
            const cueX = assembly.laneXAtTime(1356000) - assembly.scrollPosition;
            facts.followedLatestCue = cueX >= 0 && cueX <= assembly.laneViewportWidth;
            require(facts.coldFirstFrame === 1356000 * 48, "Core Audio read a superseded cold position");
            assembly.togglePlayback();
            require(player.paused, "the timeline play control did not pause");
            player.armFirstDeviceReadTiming();
            facts.whilePaused = [2684000, 450000, 12000].map(rapidSeekTo);
            started = Date.now();
            stage = 132;
            break;
        case 132:
            require(player.paused && !player.buffering && !player.firstDeviceReadWallMillis(),
                "a seek resumed playback while paused");
            if (Date.now() - started < 180)
                return;
            started = Date.now();
            assembly.togglePlayback();
            stage = 133;
            break;
        case 133:
            require(Date.now() - started < 15000, "Core Audio did not resume after a paused seek");
            if (!player.firstDeviceReadWallMillis())
                return;
            facts.resumedFirstFrame = player.firstDeviceReadStartFrame();
            facts.resumeMillis = player.firstDeviceReadWallMillis() - started;
            require(facts.resumedFirstFrame === 12000 * 48, "Core Audio resumed at a superseded paused position");
            assembly.stopTransport();
            require(!player.active && !player.buffering, "stopping left a waiting transport active");
            require(facts.whileBuffering.every(seek => seek.displayed === seek.target)
                && facts.whilePaused.every(seek => seek.displayed === seek.target),
                "the displayed playhead returned to a superseded position");
            if (rapidSeekZoomed) {
                require(facts.whileBuffering.every(seek => seek.scroll === facts.scrollBeforeBurst),
                    "the viewport scrolled through intermediate cues");
                require(facts.followedLatestCue, "the viewport did not follow the final cue");
            }
            finish();
            break;
        case 134: {
            require(Date.now() - started < 12000 && !player.errorText, "the cold preview did not start");
            const firstRead = player.firstDeviceReadWallMillis();
            if (!player.active || (!player.buffering && !firstRead)) return;
            // A fast source can be audible before the next GUI probe tick.
            // Check its position before stopping it and measuring the edit.
            facts.preEditCancelledWhileBuffering = !firstRead;
            facts.preEditStillPreparingSources = soundAssemblyController.preparingPlayback;
            if (firstRead)
                require(player.firstDeviceReadStartFrame() === 2684000 * 48, "the pre-edit preview read the wrong frame");
            started = Date.now();
            assembly.stopTransport();
            player.armFirstDeviceReadTiming();
            facts.cancelMillis = Date.now() - started;
            require(!player.active && !player.buffering, "cancellation left the cold preview active");
            stage = 135;
            return;
        }
        case 135: {
            require(Date.now() - started < 12000, "cancelling did not release the preview worker");
            if (render.running || Date.now() - started < 200) return;
            require(!player.active && !player.firstDeviceReadWallMillis(), "cancelled preview produced audio");
            const track = assembly.tracks.findIndex(item => item.name === "02 Guest");
            const clip = assembly.tracks[track]?.clips.find(item => item.timelineStartMillis === 2670000);
            require(clip, "the tail dialogue clip is missing");
            assembly.selectClip(track, clip.id);
            if (proveEditedSound)
                beforeEditedTransport = assembly.copyAssembly(assembly.document);
            facts.beforeEditedRevision = assembly.document.revisionId;
            facts.editedClipId = clip.id;
            lastEditedUiTick = editedUiStart = Date.now();
            watchingEditedPlayback = true;
            assembly.setClipValue("gainCentibels", -375);
            facts.editCallMillis = Date.now() - editedUiStart;
            require(assembly.tracks[track].clips.find(item => item.id === clip.id)?.gainCentibels === -375,
                "the manual edit after cancellation did not stick");
            assembly.clearTimeSelection();
            assembly.seekTo(2684000);
            player.armFirstDeviceReadTiming();
            started = Date.now();
            assembly.togglePlayback();
            facts.editedPlayCallMillis = Date.now() - started;
            facts.editedRevision = assembly.document.revisionId;
            require(facts.editedRevision > facts.beforeEditedRevision, "playback did not checkpoint the edited revision");
            stage = 136;
            return;
        }
        case 136:
            require(Date.now() - started < 15000 && !player.errorText, "the edited tail did not reach the audio device");
            if (!player.firstDeviceReadWallMillis()) return;
            facts.editedTailFirstDeviceReadMillis = player.firstDeviceReadWallMillis() - started;
            facts.editedTailFrame = player.firstDeviceReadStartFrame();
            require(facts.editedTailFrame === 2684000 * 48, "the edited tail started at the wrong frame");
            require(assembly.previewCurrent && assembly.clipById(facts.editedClipId)?.gainCentibels === -375,
                "the edited revision did not remain current during playback");
            editedDeviceObservedAt = Date.now();
            stage = 137;
            return;
        case 137:
            if (Date.now() - editedDeviceObservedAt < 250) return;
            require(editedUiFirstTick >= 0, "the GUI heartbeat did not resume");
            facts.editedUiFirstTickMillis = editedUiFirstTick;
            facts.editedUiMaxGapMillis = editedUiMaxGap;
            facts.editedPreparationStages = editedPreparationStages;
            watchingEditedPlayback = false;
            if (codecSeek) {
                // Start just before the ordinary startup window ends, then seek to
                // the earlier prefix and return to the edited dialogue.
                facts.seekStartedWhilePreparing = render.preparingPlayback;
                beginLiveSeek();
                return;
            }
            if (seekBursts) {
                facts.seekBursts = [];
                stage = 166;
                return;
            }
            assembly.stopTransport();
            if (proveEditedSound) {
                render.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
                render.exportAssembly(beforeEditedTransport, url("Unedited tail.wav"), 2669000, 2690000);
                stage = 138;
            } else {
                finish();
            }
            return;
        case 166: {
            require(player.playing && assembly.previewCurrent && !player.errorText, "playback stopped during a seek burst");
            if (burstCommands.length < intermediateCues.length) {
                burstCommands.push(rapidSeekTo(intermediateCues[burstCommands.length]));
                return;
            }
            const target = burstDestinations[burstIndex];
            player.armFirstDeviceReadTiming(target * 48);
            player.armAuditionContinuityCheck(target * 48);
            started = Date.now();
            burstCommands.push(rapidSeekTo(target));
            stage = 167;
            return;
        }
        case 167: {
            require(player.playing && assembly.previewCurrent && !player.errorText, "playback stopped at the final cue");
            require(Date.now() - started < 15000, "the last cue did not reach Core Audio");
            const first = player.firstDeviceReadWallMillis();
            if (!first || Date.now() - first < 700) return;
            const target = burstDestinations[burstIndex];
            require(player.firstDeviceReadStartFrame() === target * 48 && player.position > target,
                "Core Audio did not continue from the final cue");
            require(burstCommands.every(seek => seek.displayed === seek.target), "the displayed playhead lost the latest cue");
            facts.seekBursts.push({targetMillis: target, commands: burstCommands,
                firstDeviceFrame: player.firstDeviceReadStartFrame(), firstDeviceReadMillis: first - started,
                observedMillis: Date.now() - first, engineAdvancedMillis: player.position - target,
                sourcesStillPreparing: render.preparingPlayback, device: player.finishAuditionContinuityCheck()});
            if (++burstIndex < burstDestinations.length) {
                burstCommands = [];
                stage = 166;
            } else {
                assembly.stopTransport();
                finish();
            }
            return;
        }
        case 138:
            if (render.running) return;
            require(render.hasResult, render.errorText || "the original tail proof could not render");
            render.exportAssembly(assembly.document, url("Edited tail.wav"), 2669000, 2690000);
            stage = 139;
            return;
        case 139:
            if (render.running) return;
            require(render.hasResult, render.errorText || "the edited tail proof could not render");
            shell.saveProjectTo(url("Edited audition.wave"));
            stage = 149;
            return;
        case 148:
            if (render.running) return;
            require(render.hasResult, render.errorText || "the reopened edit proof could not render");
            finish();
            return;
        case 149:
            if (independentEditor.busy) return;
            require(independentEditor.projectPath.endsWith("/Edited audition.wave"), "the edited revision could not be saved");
            finish();
            return;
        case 101:
            if (!independentEditor.busy) {
                facts.saveMillis = Date.now() - saveStarted;
                finish();
            }
            break;
        case 120:
            if (!player.playing || !assembly.previewCurrent || render.running)
                return;
            player.armAuditionContinuityCheck();
            firstPlayPosition = player.position;
            saveStarted = Date.now();
            require(shell.saveProject(false) && independentEditor.busy && player.playing,
                "the project Save action stopped the playing device");
            stage = 121;
            break;
        case 121:
            require(player.playing && player.position >= firstPlayPosition,
                "saving stopped or moved the playing device");
            if (independentEditor.busy || player.position < firstPlayPosition + 80)
                return;
            facts.saveMillis = Date.now() - saveStarted;
            facts.playedDuringSaveMillis = player.position - firstPlayPosition;
            facts.device = player.finishAuditionContinuityCheck();
            require(!shell.projectDirty && facts.device.missing_frames === 0 && facts.device.switches === 0,
                "the playback save interrupted the audio or did not finish saving");
            finish();
            break;
        case 104:
            if (!mixPreparedAt && !render.running)
                mixPreparedAt = Date.now();
            require(Date.now() - started < 240000, "Core Audio did not begin the interview preview");
            if (coldTail && !coldTailAtomic && sampleIndex === 0 && assembly.previewBuffering && !facts.coldTailBufferingShown) {
                facts.coldTailBufferingShown = true;
                if (captureBuffering)
                    assembly.grabToImage(result => result.saveToFile(fixtureRoot + "/Cold tail buffering.png"));
            }
            if (!player.playing)
                return;
            // QAudioSink starts before the first mixer meter update reaches QML.
            if (player.assemblyTrackPeaks.length !== 12)
                return;
            if (transportOnly) {
                firstDeviceReadAt = player.firstDeviceReadWallMillis();
                if (!firstDeviceReadAt)
                    return;
                require(player.firstDeviceReadStartFrame() === sampleStarts[sampleIndex] * 48,
                    "the initial playback reached the device at the wrong frame");
                if (coldTail && !coldTailAtomic && sampleIndex === 0) {
                    if (assembly.previewBuffering)
                        return;
                    require(firstDeviceReadAt - started < 300 || facts.coldTailBufferingShown,
                        "cold playback waited without indicating audio buffering");
                    facts.coldTailBufferingCleared = true;
                }
                sampledDialoguePeak = Math.max(sampledDialoguePeak, dialoguePeakAt(sampleStarts[sampleIndex]));
            }
            if (!firstMeterAt)
                firstMeterAt = Date.now();
            if (coldJump) {
                const peak = dialoguePeakAt(0);
                if (player.position < 64 || peak <= -70)
                    return;
                facts.coldHead = {firstDeviceReadMillis: firstDeviceReadAt - started,
                    firstDeviceFrame: player.firstDeviceReadStartFrame(),
                    firstPlaybackMillis: firstMeterAt - started,
                    samplesAdvancedMillis: player.position, dialoguePeakDbfs: peak};
                facts.jumpRequestedDuringPreparation = render.preparingPlayback;
                beginLiveSeek();
                return;
            }
            firstPlayWall = Date.now();
            firstPlayPosition = player.position;
            stage = 105;
            break;
        case 105: {
            if (!mixPreparedAt && !render.running)
                mixPreparedAt = Date.now();
            const peak = dialoguePeakAt(sampleStarts[sampleIndex]);
            sampledDialoguePeak = Math.max(sampledDialoguePeak, peak);
            const advanced = player.position - firstPlayPosition;
            if (advanced < 1600 || (!transportOnly && render.running))
                return;
            if (transportOnly && sampledDialoguePeak <= -70) {
                require(advanced < 5000, "no active dialogue near " + sampleStarts[sampleIndex] + " ms");
                return;
            }
            const elapsed = Date.now() - firstPlayWall;
            if (sampleIndex === 0 && !transportOnly) {
                assembly.setBusValue(0, "gainCentibels", -100);
                assembly.setBusValue(1, "gainCentibels", -250);
                require(player.playing && assembly.previewCurrent, "adjusting the faders broke live playback");
            }
            playbackMetrics.push({startMillis: sampleStarts[sampleIndex], preparationMillis: mixPreparedAt ? mixPreparedAt - started : undefined,
                firstPlaybackMillis: firstMeterAt - started,
                firstDeviceReadMillis: transportOnly ? firstDeviceReadAt - started : undefined,
                firstDeviceFrame: transportOnly ? player.firstDeviceReadStartFrame() : undefined,
                reusedMixPlan: warmPlayback,
                engineAdvancedMillis: advanced, wallMillis: elapsed,
                dialoguePeakDbfs: sampledDialoguePeak, sourcesReused: render.reusedSourceCount});
            if (render.running)
                stage = 113;
            else
                continueAfterSample();
            break;
        }
        case 106:
            if (independentEditor.busy)
                return;
            facts.saveMillis = Date.now() - saveStarted;
            render.exportOptions = {format: "flac24", sampleRate: 48000, channels: 2};
            started = Date.now();
            render.exportAssembly(assembly.document, url("Interview master.flac"));
            stage = 107;
            break;
        case 107:
            if (render.running)
                return;
            require(render.hasResult, "master export failed");
            facts.masterMillis = Date.now() - started;
            facts.masterLufs = render.integratedLufs;
            facts.masterTruePeakDbtp = render.truePeakDbtp;
            started = Date.now();
            render.exportStems(assembly.document, url("bus-delivery"), true);
            stage = 108;
            break;
        case 108:
            if (render.running)
                return;
            require(render.hasResult && render.stemCount === 3, "three routed stems were not published");
            facts.busStemsPath = render.outputPath;
            facts.busStemsMillis = Date.now() - started;
            started = Date.now();
            render.exportStems(assembly.document, url("track-delivery"), false);
            stage = 109;
            break;
        case 109:
            if (render.running)
                return;
            require(render.hasResult && render.stemCount === 12, "twelve track stems were not published");
            facts.trackStemsPath = render.outputPath;
            facts.trackStemsMillis = Date.now() - started;
            finish();
            break;
        case 110:
            if (!render.running) {
                require(render.hasResult, "reopened master export failed");
                facts.renderMillis = Date.now() - started;
                finish();
            }
            break;
        case 111:
            // The launcher observes the normal recovery checkpoint, then kills this fixture.
            break;
        case 112: {
            require(player.playing && assembly.previewCurrent && !player.errorText, "playback stopped during live seek");
            const target = liveSeekTargets[liveSeekIndex];
            // Allow for the device and meter period, but require consumption
            // past the new position rather than a UI-only playhead move.
            const advanced = player.position - target;
            const peak = dialoguePeakAt(target);
            const deviceTime = transportOnly ? player.firstDeviceReadWallMillis() : 0;
            // The window boundary in the codec fixture is in a quiet pause.
            const needsSignal = !checkSeekContinuity || liveSeekIndex !== 0;
            if (checkSeekContinuity && deviceTime && !liveSeekContinuityArmed) {
                player.armAuditionContinuityCheck();
                liveSeekContinuityArmed = true;
            }
            const minimumAdvance = checkSeekContinuity ? 150 : 64;
            if (advanced < minimumAdvance || advanced > 1500 || (needsSignal && peak <= -70) || (transportOnly && !deviceTime)) {
                require(Date.now() - started < (denoiseCache ? 60000 : 10000), "new audio did not arrive after live seek");
                return;
            }
            if (transportOnly)
                require(player.firstDeviceReadStartFrame() === target * 48, "the live seek reached the wrong device frame");
            const device = checkSeekContinuity ? player.finishAuditionContinuityCheck() : undefined;
            if (codecSeek)
                require(device.missing_frames === 0, "Core Audio ran out of frames after the seek");
            liveSeekMetrics.push({targetMillis: target, wallMillis: Date.now() - started,
                firstDeviceReadMillis: transportOnly ? deviceTime - started : undefined,
                firstDeviceFrame: transportOnly ? player.firstDeviceReadStartFrame() : undefined,
                engineAdvancedMillis: advanced, dialoguePeakDbfs: peak, device});
            if (denoiseCache)
                denoiseProbe.seeks = liveSeekMetrics;
            if (++liveSeekIndex < liveSeekTargets.length) {
                beginLiveSeek();
                return;
            }
            if (denoiseCache) {
                stage = 161;
                return;
            }
            facts.liveSeeks = liveSeekMetrics;
            assembly.stopPlayback();
            finish();
            break;
        }
        case 113:
            if (!render.running) {
                playbackMetrics[sampleIndex].preparationMillis = Date.now() - started;
                playbackMetrics[sampleIndex].sourcesReused = render.reusedSourceCount;
                continueAfterSample();
            }
            break;
        case 114:
            if (render.running)
                return;
            require(!render.hasResult && /Not enough disk space|磁盘空间不足/.test(render.errorText),
                render.errorText || "master was admitted to a volume with insufficient space");
            facts.masterAdmissionMillis = Date.now() - started;
            started = Date.now();
            render.exportStems(assembly.document, url("limited"), false);
            stage = 115;
            break;
        case 115:
            if (render.running)
                return;
            require(!render.hasResult && /Not enough disk space|磁盘空间不足/.test(render.errorText),
                render.errorText || "stems were admitted to a volume with insufficient space");
            facts.stemsAdmissionMillis = Date.now() - started;
            render.exportAssembly(assembly.document, url("Interrupted master.wav"));
            stage = 116;
            break;
        case 116:
            require(render.running, "render completed before the cancellation check");
            if (render.progress < 0.62)
                return;
            render.cancel();
            require(!render.running && !render.hasResult, "interrupted delivery returned a result");
            facts.cancelledDelivery = true;
            render.exportOptions = {format: "flac24", sampleRate: 48000, channels: 2};
            started = Date.now();
            render.exportAssembly(assembly.document, url("Interview reopened master.flac"));
            stage = 110;
            break;
        }
    }

    Timer {
        interval: smoke.stage === 166 ? 16 : 50
        running: !!smoke.fixtureRoot && !smoke.reportJson
        repeat: true
        onTriggered: {
            try {
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts});
            }
        }
    }
}
