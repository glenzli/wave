//! Opt-in validation using the production editor, mixer and portable project paths.
pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: smoke
    required property var shell
    required property var assembly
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
    readonly property var sampleStarts: coldJump ? [0] : coldTail ? [2684000, 12000, 1356000] : [12000, 1356000, 2684000]
    property int sampleIndex: 0
    property var playbackMetrics: []
    property int liveSeekIndex: 0
    property var liveSeekMetrics: []
    readonly property var liveSeekTargets: coldJump ? [2684000, 0] : [1356000, 2684000]
    readonly property bool coldJump: phase === "interview-transport-cold-jump"
    readonly property bool coldTailAtomic: phase === "interview-transport-tail-atomic"
    readonly property bool captureBuffering: phase === "interview-transport-tail-screenshot"
    readonly property bool coldTail: phase === "interview-transport-tail" || coldTailAtomic || captureBuffering
    readonly property bool rapidSeekZoomed: phase === "interview-transport-rapid-seek-zoomed"
    readonly property bool rapidSeek: phase === "interview-transport-rapid-seek" || rapidSeekZoomed
    readonly property bool transportOnly: phase === "interview-transport" || coldJump || coldTail || rapidSeek
    readonly property bool saveWhilePlaying: phase === "interview-save-playing"
    readonly property bool reopenPlayingSave: phase === "interview-save-playing-reopen"
    readonly property int projectDuration: 2700000
    readonly property string title: "Community Workshop Interview"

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

    function rapidSeekTo(target) {
        const before = Date.now();
        assembly.seekTo(target);
        return {target, displayed: assembly.playheadMillis, scroll: assembly.scrollPosition, buffering: player.buffering,
            commandMillis: Date.now() - before};
    }

    function beginLiveSeek() {
        require(assembly.previewCurrent && player.playing, "live seek requires active playback");
        started = Date.now();
        assembly.seekTo(liveSeekTargets[liveSeekIndex]);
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

    function step() {
        const render = soundAssemblyController;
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
            if (phase === "interview-storage") {
                render.exportOptions = {format: "wav_pcm24", sampleRate: 48000, channels: 2};
                started = Date.now();
                render.exportAssembly(assembly.document, url("limited/Interview master.wav"));
                stage = 114;
                return;
            }
            require(transportOnly || phase === "interview-deliver", "unknown interview check phase");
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
            if (advanced < 64 || advanced > 1500 || peak <= -70) {
                require(Date.now() - started < 10000, "new audio did not arrive after live seek");
                return;
            }
            liveSeekMetrics.push({targetMillis: target, wallMillis: Date.now() - started,
                engineAdvancedMillis: advanced, dialoguePeakDbfs: peak});
            if (++liveSeekIndex < liveSeekTargets.length) {
                beginLiveSeek();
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
        interval: 50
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
