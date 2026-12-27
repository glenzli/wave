//! Native audition and adoption of one composable timeline edit, regardless
//! of whether the proposal came from the Wave chat or external Codex.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop
import "Timecode.js" as Timecode

Popup {
    id: review
    objectName: "waveTimelineReview"
    required property var shell
    required property var workspace

    property var proposal: null
    property string status: ""
    property string playingRole: ""
    property string pendingMixRole: ""
    property string preparedMixRole: ""
    property real auditionStartMillis: 0
    property string targetLabel: ""
    property var savedMix: null
    property var volumeReview: null
    property bool compareMix: true
    property bool heardOriginal: false
    property bool heardEdit: false
    property bool heardSound: false
    property string notice: ""
    readonly property var details: volumeReview || waveExternalAudioEdit.details || ({})
    readonly property bool ready: status === "review_required"
    readonly property bool running: waveExternalAudioEdit.running
    readonly property bool accepting: waveExternalAudioEdit.accepting
    readonly property bool auditioned: volumeReview ? heardOriginal && heardEdit
        : (!details.edited_path || heardEdit) && (!details.sound_path || heardSound)
    readonly property bool mixAvailable: !!savedMix && !!details.proposed_mix
    readonly property bool listeningToMix: mixAvailable && compareMix
    readonly property bool preparingMix: pendingMixRole.length > 0
    readonly property real mixStartMillis: details.denoise ? Math.max(0, details.start_ms - 500) : details.start_ms || 0
    readonly property real mixEndMillis: details.denoise
        ? Math.min(workspace.durationMillis, details.start_ms + details.audition_duration_ms + 500)
        : (details.start_ms || 0) + (details.audition_duration_ms || 0)
    readonly property real auditionDurationMillis: listeningToMix ? mixEndMillis - mixStartMillis : details.audition_duration_ms || 0

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(564, parent.width - 32)
    padding: Theme.spaceLg
    modal: true
    focus: true
    closePolicy: Popup.NoAutoClose
    background: Rectangle {
        radius: Theme.dialogRadius
        color: Theme.panelRaised
        border.color: Theme.border
    }

    function present(job: var): bool {
        if (visible || shell.processing || !job.plan || !shell.flushDrafts())
            return false;
        const context = shell.externalMcpContext;
        if (!context || !context.available || !context.selection
            || context.project_id !== job.project_id || context.revision_id !== job.revision_id
            || context.selection.clip_id !== job.clip_id || context.selection.start_ms > job.plan.start_ms
            || context.selection.end_ms < job.plan.end_ms)
            return false;
        const clip = workspace.clipById(context.selection.clip_id);
        if (!clip)
            return false;
        const pinned = (workspace.document.clipSources || []).find(source => source.clipId === clip.id);
        const asset = workspace.sourceAsset(clip);
        if (!pinned || !asset)
            return false;
        const savedSource = Object.assign({}, asset, pinned, { id: clip.assetId, adjustmentRevision: clip.adjustmentRevisionId });
        const offset = clip.sourceStartMillis - clip.timelineStartMillis;
        const request = {
            kind: "denoise", asset_id: clip.assetId, adjustment_revision: Number(clip.adjustmentRevisionId),
            start_ms: job.plan.start_ms + offset, end_ms: job.plan.end_ms + offset,
            target: { project_id: job.project_id, revision_id: job.revision_id,
                track_id: context.selection.track_id, clip_id: clip.id,
                start_ms: job.plan.start_ms, end_ms: job.plan.end_ms }
        };
        player.stop();
        workspace.stopPlayback();
        materialPlayer.stop();
        proposal = job;
        volumeReview = null;
        savedMix = workspace.clone(workspace.document);
        compareMix = true;
        preparedMixRole = "";
        const track = workspace.tracks.find(value => value.id === context.selection.track_id);
        targetLabel = (track ? track.name + " / " : "") + SoundSemantics.sourceTitle(asset);
        status = "running";
        notice = "";
        heardEdit = false;
        heardSound = false;
        playingRole = "";
        shell.requestActivate();
        open();
        waveExternalAudioEdit.requestPlan(request, savedSource, job.plan, savedMix, job.job_id, inferencePrefs.runtimeEndpoint);
        return true;
    }

    function presentVolume(id: string, edits: var, candidate: var): bool {
        if (visible || !workspace.hasDocument)
            return false;
        const times = edits.edits.map(point => point.start_ms);
        const start = Math.max(0, Math.min(...times) - 750);
        const end = Math.min(workspace.durationMillis, Math.max(...times) + 750, start + 60000);
        if (!(end > start))
            return false;
        player.stop();
        workspace.stopPlayback();
        stopAudition();
        proposal = {assistant_id: id, volumeEdits: edits};
        savedMix = workspace.copyAssembly(workspace.document);
        volumeReview = {proposed_mix: candidate, start_ms: start, end_ms: end, audition_duration_ms: end - start};
        const targets = new Set(edits.edits.map(point => point.track_id));
        targetLabel = workspace.tracks.filter(track => targets.has(track.id)).map(track => track.name).join(" · ");
        compareMix = true;
        preparedMixRole = "";
        heardOriginal = false;
        heardEdit = false;
        heardSound = false;
        notice = "";
        status = "review_required";
        open();
        return true;
    }

    function report(state: string, result: var): void {
        if (!proposal)
            return;
        if (proposal.assistant_id) {
            if (state === "applied" || state === "dismissed")
                waveAssistant.resolve(proposal.assistant_id, state);
        } else {
            waveExternalMcp.report(proposal.job_id, state, result || ({}));
        }
    }

    function audition(role: string, path: string): void {
        if (!ready || (!path && !volumeReview) || preparingMix)
            return;
        const stop = materialPlayer.active && playingRole === role;
        const compare = materialPlayer.active && playingRole && playingRole !== "sound" && role !== "sound";
        const position = compare ? materialPlayer.position : 0;
        auditionStartMillis = position < auditionDurationMillis ? position : 0;
        stopAudition();
        if (stop)
            return;
        notice = "";
        if (listeningToMix && role !== "sound") {
            const revision = role === "original" ? savedMix : details.proposed_mix;
            if (preparedMixRole === role && waveProposalMix.hasPreview) {
                playMix(role);
                return;
            }
            if (volumeReview && preparedMixRole && waveProposalMix.updatePreviewMix(revision, false)) {
                preparedMixRole = role;
                playMix(role);
                return;
            }
            pendingMixRole = role;
            preparedMixRole = "";
            waveProposalMix.prepareRangePreview(revision, mixStartMillis, mixEndMillis);
        } else {
            playingRole = role;
            materialPlayer.play(path, auditionStartMillis, role === "sound" ? details.sound_duration_ms : 0);
        }
    }

    function stopAudition(): void {
        playingRole = "";
        pendingMixRole = "";
        materialPlayer.stop();
        if (waveProposalMix.running)
            waveProposalMix.cancel();
    }

    function playMix(role: string): void {
        playingRole = role;
        if (!waveProposalMix.playPreview(auditionStartMillis)) {
            notice = waveProposalMix.errorText;
            playingRole = "";
        }
    }

    function adopt(): void {
        if (!ready || !auditioned || preparingMix || !shell.flushDrafts())
            return;
        stopAudition();
        if (volumeReview) {
            if (!shell.adoptAssistantVolume(proposal.assistant_id, proposal.volumeEdits)) {
                notice = qsTr("The project changed. Ask again before applying the automation.");
                return;
            }
            proposal = null;
            volumeReview = null;
            status = "";
            close();
            return;
        }
        status = "applying";
        report(status, ({}));
        waveExternalAudioEdit.accept("replace", qsTr("Sound effects"));
    }

    function dismiss(): void {
        if (accepting)
            return;
        if (proposal && (status !== "failed" || proposal.assistant_id))
            report("dismissed", ({}));
        proposal = null;
        status = "";
        stopAudition();
        if (!volumeReview) waveExternalAudioEdit.discard();
        volumeReview = null;
        close();
    }

    function range(start: int, end: int): string {
        return `${Timecode.format(start)} – ${Timecode.format(end)}`;
    }

    function operationSummary(): string {
        if (volumeReview)
            return qsTr("Volume automation");
        const labels = [];
        if (details.trim) labels.push(qsTr("Keep the displayed range"));
        if (details.denoise) labels.push(qsTr("Denoise"));
        if (details.gain_delta !== undefined && details.gain_delta !== null) {
            const value = details.gain_delta / 100;
            labels.push(qsTr("Gain %1 dB").arg(value > 0 ? "+" + value : value));
        }
        return labels.join(" · ");
    }

    Connections {
        target: materialPlayer
        function onPositionChanged(): void {
            if (!review.ready || materialPlayer.position <= review.auditionStartMillis || materialPlayer.errorText)
                return;
            if (review.playingRole === "edit") {
                const editStart = review.listeningToMix ? review.details.start_ms - review.mixStartMillis : 0;
                if (materialPlayer.position > editStart && review.auditionStartMillis < editStart + review.details.audition_duration_ms)
                    review.heardEdit = true;
            }
            if (review.playingRole === "original") review.heardOriginal = true;
            if (review.playingRole === "sound") review.heardSound = true;
        }
    }

    Connections {
        target: waveProposalMix
        function onStateChanged(): void {
            if (!review.ready || !review.preparingMix || waveProposalMix.running)
                return;
            const role = review.pendingMixRole;
            review.pendingMixRole = "";
            if (waveProposalMix.errorText || !waveProposalMix.hasPreview) {
                review.notice = waveProposalMix.errorText;
                return;
            }
            review.preparedMixRole = role;
            review.playMix(role);
        }
    }

    Connections {
        target: waveExternalAudioEdit
        function onStateChanged(): void {
            if (!review.proposal || review.volumeReview || waveExternalAudioEdit.running || waveExternalAudioEdit.accepting)
                return;
            if (waveExternalAudioEdit.error) {
                if (review.status === "running" || review.status === "applying")
                    review.report("failed", { error: "audio_workflow_failed" });
                review.status = "failed";
                review.notice = waveExternalAudioEdit.error;
            } else if (review.status === "running" && (review.details.edited_path || review.details.sound_path)) {
                review.status = "review_required";
                review.notice = review.details.mix_audition_error || "";
                review.report(review.status, ({}));
            }
        }
        function onAccepted(result: var): void {
            review.report("applied", result);
            review.proposal = null;
            backend.refresh();
            shell.refreshSources();
            shell.projectDirty = true;
            if (result.timeline_changed) {
                const revision = backend.soundAssembly(result.project_id);
                if (revision && !revision.error) {
                    workspace.acceptClipRevision(revision);
                    const clipId = result.clip_ids[0];
                    const location = workspace.clipLocation(clipId);
                    if (location) {
                        workspace.selectClip(location.trackIndex, clipId);
                        workspace.seekTo(workspace.selectedClip.timelineStartMillis);
                    }
                }
            } else if (result.asset_ids.length) {
                workspace.revealMaterial(result.asset_ids[0]);
            }
            shell.notice = qsTr("AI proposal applied.");
            review.close();
        }
    }

    onClosed: {
        stopAudition();
        savedMix = null;
        preparedMixRole = "";
    }

    contentItem: ColumnLayout {
        spacing: Theme.spaceMd
        RowLayout {
            Layout.fillWidth: true
            EchoIcon { source: "qrc:/EchoDesktop/icons/sparkles.svg"; size: 16; color: Theme.accent }
            Label {
                Layout.fillWidth: true
                text: qsTr("AI edit proposal")
                color: Theme.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
            }
            BusyIndicator { visible: review.running || review.accepting || review.preparingMix; running: visible; implicitWidth: 22; implicitHeight: 22 }
        }
        Label {
            Layout.fillWidth: true
            text: review.targetLabel
            textFormat: Text.PlainText
            elide: Text.ElideMiddle
            color: Theme.textPrimary
        }
        Label {
            Layout.fillWidth: true
            visible: review.running || review.ready || review.accepting
            text: review.running ? qsTr("Preparing the requested edits…")
                : review.accepting ? qsTr("Applying the proposal…")
                : review.preparingMix ? qsTr("Preparing the mix audition…")
                : review.listeningToMix ? qsTr("Compare the edit with the other tracks and bus effects in place.")
                : qsTr("Audition the candidates, then apply the proposal together.")
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }
        EchoSegmentedControl {
            visible: review.mixAvailable && review.ready && !review.volumeReview
            model: [qsTr("Project mix"), qsTr("Isolated clip")]
            currentIndex: review.compareMix ? 0 : 1
            onActivated: index => {
                if (review.compareMix === (index === 0))
                    return;
                review.stopAudition();
                review.compareMix = index === 0;
                review.notice = "";
            }
        }
        Label {
            Layout.fillWidth: true
            visible: review.ready && review.listeningToMix && (!!review.details.denoise || !!review.volumeReview)
            text: qsTr("Listening window %1").arg(review.range(review.mixStartMillis, review.mixEndMillis))
            color: Theme.textMuted
        }
        Repeater {
            model: [
                { roleName: "original", label: review.listeningToMix ? qsTr("Original mix") : qsTr("Original selection"), path: review.details.input_path,
                    timing: review.range(review.details.start_ms || 0, review.details.end_ms || 0) },
                { roleName: "edit", label: review.listeningToMix ? qsTr("Proposed mix · %1").arg(review.operationSummary()) : review.operationSummary(), path: review.details.edited_path,
                    timing: review.range(review.details.start_ms || 0, review.details.end_ms || 0) },
                { roleName: "sound", label: review.details.placement ? qsTr("Generated sound on the timeline") : qsTr("Generated sound in project materials"),
                    path: review.details.sound_path, timing: review.details.placement
                        ? review.range(review.details.placement.start_ms, review.details.placement.start_ms + review.details.sound_duration_ms)
                        : qsTr("%1 s").arg((review.details.sound_duration_ms || 0) / 1000) }
            ]
            delegate: RowLayout {
                required property var modelData
                Layout.fillWidth: true
                visible: !!modelData.path || (!!review.volumeReview && modelData.roleName !== "sound")
                Label {
                    Layout.fillWidth: true
                    text: modelData.label
                    color: Theme.textPrimary
                    wrapMode: Text.WordWrap
                }
                Label {
                    text: modelData.timing
                    color: Theme.textMuted
                    font.family: "Menlo"
                    font.pixelSize: Theme.fontMeta
                }
                EchoIconButton {
                    objectName: "auditionPlan-" + modelData.roleName
                    readonly property bool playing: materialPlayer.active && review.playingRole === modelData.roleName
                    source: playing ? "qrc:/EchoDesktop/icons/stop.svg" : "qrc:/EchoDesktop/icons/play.svg"
                    toolTipText: playing ? qsTr("Stop %1").arg(modelData.label) : qsTr("Audition %1").arg(modelData.label)
                    enabled: review.ready && !review.preparingMix && (!!modelData.path || !!review.volumeReview)
                    onClicked: review.audition(modelData.roleName, modelData.path)
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: !!review.details.edited_path && review.details.audition_duration_ms < review.details.end_ms - review.details.start_ms
            text: qsTr("Audition covers the first minute of the selection.")
            color: Theme.textMuted
            wrapMode: Text.Wrap
        }
        Label {
            Layout.fillWidth: true
            visible: review.ready && (!!review.details.edited_path || !!review.volumeReview)
            text: qsTr("Switch takes during playback to compare at the same time.")
            color: Theme.textMuted
            wrapMode: Text.Wrap
        }
        Label {
            Layout.fillWidth: true
            visible: text.length > 0
            text: review.notice || (review.playingRole ? materialPlayer.errorText : "")
            color: Theme.warningText
            wrapMode: Text.Wrap
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSm
            Item { Layout.fillWidth: true }
            EchoButton {
                text: qsTr("Dismiss proposal")
                ghost: true
                enabled: !review.accepting
                onClicked: review.dismiss()
            }
            EchoButton {
                objectName: "adoptTimelinePlan"
                text: qsTr("Apply proposal")
                enabled: review.ready && review.auditioned && !review.preparingMix
                onClicked: review.adopt()
            }
        }
    }
}
