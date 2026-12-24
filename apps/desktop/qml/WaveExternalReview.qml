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
    property bool heardEdit: false
    property bool heardSound: false
    property string notice: ""
    readonly property var details: waveExternalAudioEdit.details || ({})
    readonly property bool ready: status === "review_required"
    readonly property bool running: waveExternalAudioEdit.running
    readonly property bool accepting: waveExternalAudioEdit.accepting
    readonly property bool auditioned: (!details.edited_path || heardEdit) && (!details.sound_path || heardSound)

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
        const clip = workspace.selectedClip;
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
        status = "running";
        notice = "";
        heardEdit = false;
        heardSound = false;
        playingRole = "";
        shell.requestActivate();
        open();
        waveExternalAudioEdit.requestPlan(request, savedSource, job.plan, job.job_id, inferencePrefs.runtimeEndpoint);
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
        if (!ready || !path)
            return;
        const stop = materialPlayer.active && playingRole === role;
        materialPlayer.stop();
        playingRole = stop ? "" : role;
        if (!stop)
            materialPlayer.play(path);
    }

    function adopt(): void {
        if (!ready || !auditioned || !shell.flushDrafts())
            return;
        materialPlayer.stop();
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
        waveExternalAudioEdit.discard();
        close();
    }

    function range(start: int, end: int): string {
        return `${Timecode.format(start)} – ${Timecode.format(end)}`;
    }

    function operationSummary(): string {
        const labels = [];
        if (details.trim) labels.push(qsTr("Keep the displayed range"));
        if (details.denoise) labels.push(qsTr("Denoise"));
        if (details.gain_delta !== undefined && details.gain_delta !== null) {
            const value = details.gain_delta / 100;
            labels.push(qsTr("Gain %1 dB").arg(value > 0 ? "+" + value : value));
        }
        return labels.join(" · ");
    }

    Timer {
        interval: 60
        repeat: true
        running: review.ready && materialPlayer.active && review.playingRole.length > 0
        onTriggered: {
            if (materialPlayer.position <= 0 || materialPlayer.errorText)
                return;
            if (review.playingRole === "edit") review.heardEdit = true;
            if (review.playingRole === "sound") {
                review.heardSound = true;
                if (materialPlayer.position >= review.details.sound_duration_ms)
                    materialPlayer.stop();
            }
        }
    }

    Connections {
        target: waveExternalAudioEdit
        function onStateChanged(): void {
            if (!review.proposal || waveExternalAudioEdit.running || waveExternalAudioEdit.accepting)
                return;
            if (waveExternalAudioEdit.error) {
                if (review.status === "running" || review.status === "applying")
                    review.report("failed", { error: "audio_workflow_failed" });
                review.status = "failed";
                review.notice = waveExternalAudioEdit.error;
            } else if (review.status === "running" && (review.details.edited_path || review.details.sound_path)) {
                review.status = "review_required";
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

    onClosed: materialPlayer.stop()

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
            BusyIndicator { visible: review.running || review.accepting; running: visible; implicitWidth: 22; implicitHeight: 22 }
        }
        Label {
            Layout.fillWidth: true
            visible: review.running || review.ready || review.accepting
            text: review.running ? qsTr("Preparing the requested edits…")
                : review.accepting ? qsTr("Applying the proposal…") : qsTr("Audition the candidates, then apply the proposal together.")
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }
        Repeater {
            model: [
                { roleName: "original", label: qsTr("Original selection"), path: review.details.input_path,
                    timing: review.range(review.details.start_ms || 0, review.details.end_ms || 0) },
                { roleName: "edit", label: review.operationSummary(), path: review.details.edited_path,
                    timing: review.range(review.details.start_ms || 0, review.details.end_ms || 0) },
                { roleName: "sound", label: review.details.placement ? qsTr("Generated sound on the timeline") : qsTr("Generated sound in project materials"),
                    path: review.details.sound_path, timing: review.details.placement
                        ? review.range(review.details.placement.start_ms, review.details.placement.start_ms + review.details.sound_duration_ms)
                        : qsTr("%1 s").arg((review.details.sound_duration_ms || 0) / 1000) }
            ]
            delegate: RowLayout {
                required property var modelData
                Layout.fillWidth: true
                visible: !!modelData.path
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
                    enabled: review.ready && !!modelData.path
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
            visible: text.length > 0
            text: review.notice || materialPlayer.errorText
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
                enabled: review.ready && review.auditioned
                onClicked: review.adopt()
            }
        }
    }
}
