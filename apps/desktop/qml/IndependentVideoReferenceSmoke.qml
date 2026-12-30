//! Native Cocoa picture-reference check. The harness provides an isolated audio project and a local picture.
import QtQuick

Item {
    id: smoke
    required property var shell
    required property var editor
    required property var assembly
    required property var showAction
    required property var previewPanel
    required property bool openFromEditedVideo
    required property bool measurePerformance
    required property string fixtureRoot

    property string reportJson: ""
    property int stage: 0
    property double started: 0
    property double playingSince: 0
    property double phaseStarted: 0
    property double lastScrubAt: 0
    property int scrubSteps: 0
    property int scrubTarget: 0
    property var clip: null
    property var facts: ({ playing: [], afterSeek: [] })

    function expect(condition: bool, message: string): void {
        if (!condition)
            throw new Error(message);
    }

    function stillAt(target: int): var {
        const sample = videoReference.inspectDecodedFrame();
        return sample.displayed && sample.width > 0 && sample.frame >= 0 && !sample.playing && !sample.seeking
                && sample.seek === target && Math.abs(sample.frame - target) <= 45 ? sample : null;
    }

    function findItem(item: Item, name: string): Item {
        if (item.objectName === name) return item;
        for (const child of item.children) {
            const found = findItem(child, name);
            if (found) return found;
        }
        return null;
    }

    function checkStackBelow(item: Item, name: string): bool {
        if (!item?.visible || !item.width || !item.height) return false;
        expect(item.height >= 260, name + " has insufficient room (" + item.width + " × " + item.height + ")");
        const top = item.mapToItem(shell.contentItem, 0, 0);
        const bottom = previewPanel.mapToItem(shell.contentItem, 0, previewPanel.height);
        expect(Math.abs(top.x - bottom.x) <= 1 && Math.abs(top.y - bottom.y) <= 1,
            name + " is not stacked directly below the picture");
        return true;
    }

    function tracePlayback(samples: var): void {
        const frame = videoReference.inspectDecodedFrame();
        samples.push({elapsed: Date.now() - phaseStarted, audio: shell.videoReferencePosition(),
            frame: frame.frame ?? -1, seek: frame.seek ?? -1, seeking: frame.seeking ?? false,
            playing: shell.videoReferencePlaying});
    }

    function step(): void {
        expect(!videoReference.errorText, videoReference.errorText);
        const trimStart = 12345;
        const lockedCue = 14780;
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy || !editor.hasAsset) return;
            if (!facts.minimumWindow) {
                shell.width = shell.minimumWidth;
                shell.height = shell.minimumHeight;
                facts.minimumWindow = {width: shell.minimumWidth, height: shell.minimumHeight};
                return;
            }
            facts.waveformWidthBefore = editor.timeline.width;
            if (facts.waveformWidthBefore < 300) return;
            if (openFromEditedVideo) {
                const shortcut = findItem(editor, "waveSourceVideoReference");
                if (!shortcut.visible) return;
                expect(!previewPanel.visible && !videoReference.ready, "opening audio also opened the reference automatically");
                phaseStarted = Date.now();
                shortcut.clicked();
                facts.openCallMs = Date.now() - phaseStarted;
                expect(shell.videoReferenceMatchesEditedSource, "the shortcut chose a different file");
                facts.openedFromEditedVideo = true;
            } else {
                shell.openVideoReference("file://" + fixtureRoot + "/picture.mp4");
            }
            stage = 1;
            return;
        case 1: {
            const frame = stillAt(0);
            if (!frame) return;
            expect(frame.muted, "reference audio is enabled");
            expect(previewPanel.Window.window === shell && previewPanel.parent === editor.videoReferenceHost,
                "waveform picture is not embedded in the main window");
            facts.waveformWidthWithPicture = editor.timeline.width;
            expect(Math.abs(facts.waveformWidthBefore - facts.waveformWidthWithPicture) <= 1,
                "picture reduced the waveform timeline width");
            expect(!frame.framePolling, "paused picture is still polling for frames");
            facts.initial = frame;
            if (measurePerformance) {
                facts.openToPictureMs = Date.now() - phaseStarted;
                facts.continuous = [];
                facts.liveJump = [];
                facts.scrub = [];
                phaseStarted = Date.now();
                editor.togglePlayback();
                stage = 20;
                return;
            }
            if (openFromEditedVideo) {
                if (!facts.shortcutToggled) {
                    const shortcut = findItem(editor, "waveSourceVideoReference");
                    expect(shortcut.selected, "visible picture is missing its toolbar state");
                    shortcut.clicked();
                    expect(!previewPanel.visible && !videoReference.ready, "the toolbar did not hide the picture");
                    shortcut.clicked();
                    facts.shortcutToggled = true;
                    return;
                }
                const menuButton = findItem(editor, "waveSourceActions");
                if (!facts.menuCaptureRequested) {
                    menuButton.clicked();
                    expect(menuButton.selected, "source actions did not open");
                    shell.independentSmokeCapturePath = fixtureRoot + "/source-menu.png";
                    facts.menuCaptureRequested = true;
                    return;
                }
                if (shell.independentSmokeCapturePath) return;
                expect(shell.independentSmokeCaptureSucceeded, "source actions screenshot failed");
                menuButton.clicked();
            } else {
                expect(!findItem(editor, "waveSourceVideoReference").visible,
                    "an audio-only source offered itself as a video reference");
            }
            editor.adjustment.setTrimRange(trimStart, editor.asset.durationMillis);
            stage = 2;
            return;
        }
        case 2: {
            const frame = stillAt(trimStart);
            if (!frame) return;
            facts.trim = frame;
            editor.undo();
            shell.showMultitrack();
            expect(assembly.hasDocument && assembly.tracks[0].clips.length === 1, "could not create multitrack");
            clip = assembly.tracks[0].clips[0];
            assembly.seekTo(7340);
            stage = 3;
            return;
        }
        case 3:
            assembly.seekTo(19270);
            assembly.seekTo(lockedCue);
            stage = 4;
            return;
        case 4: {
            const frame = stillAt(lockedCue);
            if (!frame) return;
            facts.latestSeek = frame;
            assembly.moveClip(0, clip.id, 370);
            expect(assembly.clipById(clip.id).timelineStartMillis === 370, "audio edit did not apply");
            expect(assembly.playheadMillis === lockedCue, "moving audio shifted the picture cue");
            stage = 5;
            return;
        }
        case 5: {
            const frame = stillAt(lockedCue);
            if (!frame) return;
            facts.afterAudioEdit = frame;
            assembly.togglePlayback();
            stage = 6;
            return;
        }
        case 6:
        case 7: {
            if (!shell.videoReferencePlaying) return;
            if (!playingSince) playingSince = Date.now();
            if (Date.now() - playingSince < 580) return;
            const before = shell.videoReferencePosition();
            const frame = videoReference.inspectDecodedFrame();
            if (!frame.playing || frame.seeking || frame.frame < 0 || !frame.width) return;
            const after = shell.videoReferencePosition();
            const gap = Math.max(before - frame.frame, frame.frame - after, 0);
            expect(frame.muted && gap <= 110, "reference picture drifted from Wave by " + gap + " ms");
            const samples = stage === 6 ? facts.playing : facts.afterSeek;
            samples.push({audio: before, video: frame.frame, gap});
            if (samples.length < 8) return;
            if (stage === 6) {
                assembly.seekTo(26370);
                playingSince = 0;
                stage = 7;
                return;
            }
            assembly.togglePlayback();
            stage = 8;
            return;
        }
        case 8: {
            const frame = stillAt(Math.round(assembly.playheadMillis));
            if (!frame) return;
            facts.paused = frame;
            findItem(previewPanel, "waveVideoReferenceClose").clicked();
            stage = 9;
            return;
        }
        case 9:
            if (previewPanel.visible) return;
            expect(!videoReference.ready, "closing the picture left it decoding");
            assembly.seekTo(8100);
            expect(showAction.enabled, "the selected picture could not be reopened");
            showAction.triggered();
            stage = 10;
            return;
        case 10: {
            const frame = stillAt(8100);
            if (!frame) return;
            facts.reopenedPreview = frame;
            expect(previewPanel.parent === assembly.videoReferenceHost, "picture did not follow the multitrack editor");
            assembly.mixerVisible = true;
            stage = 11;
            return;
        }
        case 11: {
            const mixer = findItem(assembly, "assemblyMixInspector");
            if (!checkStackBelow(mixer, "mixer")) return;
            facts.pictureAndMixer = {pictureWidth: previewPanel.width, pictureHeight: previewPanel.height,
                mixerHeight: mixer.height, timelineWidth: assembly.laneViewportWidth};
            shell.assistantVisible = true;
            stage = 12;
            return;
        }
        case 12: {
            const assistant = findItem(shell.contentItem, "waveAssistantSidebar");
            if (!checkStackBelow(assistant, "AI conversation")) return;
            expect(stillAt(8100), "opening the conversation lost the current picture");
            facts.pictureAndAssistant = {pictureWidth: previewPanel.width, pictureHeight: previewPanel.height,
                assistantHeight: assistant.height, timelineWidth: assembly.laneViewportWidth};
            expect(Math.abs(facts.pictureAndMixer.timelineWidth - facts.pictureAndAssistant.timelineWidth) <= 46,
                "conversation and picture took a second column from the timeline");
            findItem(previewPanel, "waveVideoReferenceToggle").clicked();
            stage = 13;
            return;
        }
        case 13:
            expect(previewPanel.visible && !previewPanel.active && !videoReference.ready,
                "collapsing did not release the decoder");
            expect(previewPanel.height === previewPanel.headerHeight + 1, "collapse did not return sidebar height");
            facts.collapsedHeight = previewPanel.height;
            assembly.seekTo(19270);
            findItem(previewPanel, "waveVideoReferenceToggle").clicked();
            stage = 14;
            return;
        case 14: {
            const frame = stillAt(19270);
            if (!frame) return;
            facts.expandedAtNewPlayhead = frame;
            shell.assistantVisible = false;
            stage = 15;
            return;
        }
        case 15:
            if (!checkStackBelow(findItem(assembly, "assemblyMixInspector"), "restored mixer")) return;
            expect(stillAt(19270), "returning to the mixer lost the current picture");
            if (openFromEditedVideo) {
                assembly.selectedClipId = clip.id;
                assembly.openClipEditor();
                stage = 17;
                return;
            }
            shell.assistantVisible = true;
            stage = 16;
            return;
        case 16:
            if (!openFromEditedVideo)
                expect(!videoReference.editedVideoSource.toString().length, "a late probe marked the audio-only source as video");
            reportJson = JSON.stringify({ok: true, facts});
            return;
        case 17: {
            expect(shell.clipId === clip.id, "could not enter the moved clip's waveform editor");
            const frame = stillAt(clip.sourceStartMillis);
            if (!frame) return;
            facts.clipPictureUsesSourceTime = frame;
            shell.showMultitrack();
            assembly.seekTo(19270);
            shell.assistantVisible = true;
            stage = 18;
            return;
        }
        case 18:
            if (stillAt(19270)) stage = 16;
            return;
        case 20:
            tracePlayback(facts.continuous);
            if (Date.now() - phaseStarted < 5200) return;
            expect(shell.videoReferencePlaying && shell.videoReferencePosition() > 3500,
                "waveform audio failed to start or play continuously");
            phaseStarted = Date.now();
            editor.seekOrLoad(26370);
            stage = 21;
            return;
        case 21:
            tracePlayback(facts.liveJump);
            if (Date.now() - phaseStarted < 2000) return;
            expect(shell.videoReferencePlaying && shell.videoReferencePosition() > 26500,
                "waveform audio did not resume at the jump destination");
            editor.togglePlayback();
            shell.showMultitrack();
            expect(assembly.hasDocument, "could not start the multitrack scrub check");
            assembly.seekTo(5025);
            stage = 22;
            return;
        case 22:
            if (!stillAt(5025)) return;
            phaseStarted = Date.now();
            stage = 23;
            return;
        case 23:
            if (scrubSteps < 60 && Date.now() - phaseStarted >= scrubSteps * 33) {
                scrubTarget = 5025 + ++scrubSteps * 407;
                lastScrubAt = Date.now();
                assembly.seekTo(scrubTarget);
            }
            tracePlayback(facts.scrub);
            if (scrubSteps === 60) stage = 24;
            return;
        case 24:
            tracePlayback(facts.scrub);
            if (!stillAt(scrubTarget)) return;
            facts.scrubLastFrame = stillAt(scrubTarget);
            facts.scrubSettledMs = Date.now() - lastScrubAt;
            facts.scrubInputMs = lastScrubAt - phaseStarted;
            reportJson = JSON.stringify({ok: true, facts});
            return;
        }
    }

    Timer {
        interval: smoke.measurePerformance ? 16 : 35
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        repeat: true
        onTriggered: {
            try {
                if (!smoke.started) smoke.started = Date.now();
                smoke.expect(Date.now() - smoke.started < 42000, "reference picture did not settle");
                smoke.step();
            } catch (error) {
                smoke.reportJson = JSON.stringify({ok: false, stage: smoke.stage, error: String(error), facts: smoke.facts,
                    frame: videoReference.inspectDecodedFrame(), audio: smoke.shell.videoReferencePosition()});
            }
        }
    }
}
