//! Native audition and adoption of one composable timeline edit, regardless
//! of whether the proposal came from the Wave chat or external Codex.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop
import "Timecode.js" as Timecode
import "WaveAssistantEdits.js" as AssistantEdits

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
    property var mixReview: null
    property var clipRows: []
    property bool dialogueBatch: false
    property bool batchAudition: false
    property real batchCueMillis: 0
    property int focusedClip: -1
    readonly property var includedClips: clipRows.filter(row => row.included)
    property bool compareMix: true
    property bool heardOriginal: false
    property bool heardEdit: false
    property bool heardSound: false
    property string notice: ""
    readonly property var details: mixReview || waveExternalAudioEdit.details || ({})
    readonly property bool ready: status === "review_required"
    readonly property bool running: waveExternalAudioEdit.running
    readonly property bool accepting: waveExternalAudioEdit.accepting
    readonly property bool auditioned: clipRows.length
        ? includedClips.length > 0 && includedClips.every(row => row.heardOriginal && row.heardEdit)
        : mixReview ? heardOriginal && heardEdit
        : (!details.edited_path || heardEdit) && (!details.sound_path || heardSound)
    readonly property bool mixAvailable: !!savedMix && !!details.proposed_mix
    readonly property bool listeningToMix: mixAvailable && compareMix
    readonly property bool preparingMix: pendingMixRole.length > 0
    readonly property real mixStartMillis: (details.denoise || batchAudition) ? Math.max(0, details.start_ms - 500) : details.start_ms || 0
    readonly property real mixEndMillis: (details.denoise || batchAudition)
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

    function pinnedTimelineJob(clipId: string, plan: var, jobId: string): var {
        const location = workspace.clipLocation(clipId);
        if (!location)
            return null;
        const track = workspace.tracks[location.trackIndex];
        const clip = track.clips[location.clipIndex];
        const pinned = (workspace.document.clipSources || []).find(source => source.clipId === clip.id);
        const asset = workspace.sourceAsset(clip);
        if (!pinned || !asset)
            return null;
        const offset = clip.sourceStartMillis - clip.timelineStartMillis;
        const request = {
            kind: "denoise", asset_id: clip.assetId, adjustment_revision: Number(clip.adjustmentRevisionId),
            start_ms: plan.start_ms + offset, end_ms: plan.end_ms + offset,
            target: { project_id: workspace.document.id, revision_id: Number(workspace.document.revisionId),
                track_id: track.id, clip_id: clip.id, start_ms: plan.start_ms, end_ms: plan.end_ms }
        };
        return {request: request, plan: plan, jobId: jobId,
            source: Object.assign({}, asset, pinned, {id: clip.assetId, adjustmentRevision: clip.adjustmentRevisionId}),
            title: track.name + " / " + SoundSemantics.sourceTitle(asset)};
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
        const pinned = pinnedTimelineJob(job.clip_id, job.plan, job.job_id);
        if (!pinned)
            return false;
        player.stop();
        workspace.stopPlayback();
        materialPlayer.stop();
        proposal = job;
        mixReview = null;
        savedMix = workspace.clone(workspace.document);
        compareMix = true;
        preparedMixRole = "";
        targetLabel = pinned.title;
        status = "running";
        notice = "";
        heardEdit = false;
        heardSound = false;
        playingRole = "";
        shell.requestActivate();
        open();
        waveExternalAudioEdit.requestPlan(pinned.request, pinned.source, pinned.plan, savedMix, pinned.jobId, inferencePrefs.runtimeEndpoint);
        return true;
    }

    function presentDialogue(id: string, draft: var): bool {
        if (visible || !workspace.hasDocument)
            return false;
        const jobs = [];
        for (const edit of draft.edits) {
            const job = pinnedTimelineJob(edit.clip_id, edit.plan, backend.newAssemblyObjectId());
            if (!job)
                return false;
            jobs.push(job);
        }
        startMixReview(id, draft, qsTr("Dialogue repairs"));
        dialogueBatch = true;
        if (!waveExternalAudioEdit.requestDialogue(jobs, savedMix, inferencePrefs.runtimeEndpoint)) {
            proposal = null;
            savedMix = null;
            status = "";
            dialogueBatch = false;
            return false;
        }
        status = "running";
        open();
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
        const targets = new Set(edits.edits.map(point => point.track_id));
        startMixReview(id, edits, workspace.tracks.filter(track => targets.has(track.id)).map(track => track.name).join(" · "));
        mixReview = {proposed_mix: candidate, start_ms: start, end_ms: end, audition_duration_ms: end - start};
        open();
        return true;
    }

    function presentClipGains(id: string, draft: var, gains: var): bool {
        if (visible || !workspace.hasDocument)
            return false;
        const rows = [];
        for (const gain of gains) {
            const location = workspace.clipLocation(gain.clip_id);
            if (!location)
                return false;
            const track = workspace.tracks[location.trackIndex];
            const clip = track.clips[location.clipIndex];
            rows.push({
                gain: gain, title: track.name + " / " + workspace.sourceName(clip),
                start: clip.timelineStartMillis,
                end: clip.timelineStartMillis + clip.sourceEndMillis - clip.sourceStartMillis,
                included: true, heardOriginal: false, heardEdit: false
            });
        }
        rows.sort((left, right) => left.start - right.start);
        startMixReview(id, draft, qsTr("Dialogue clip gain"));
        clipRows = rows;
        if (!focusClip(0)) {
            clipRows = [];
            proposal = null;
            savedMix = null;
            status = "";
            return false;
        }
        open();
        return true;
    }

    function startMixReview(id: string, draft: var, label: string): void {
        player.stop();
        workspace.stopPlayback();
        stopAudition();
        proposal = {assistant_id: id, draft: draft};
        savedMix = workspace.copyAssembly(workspace.document);
        targetLabel = label;
        compareMix = true;
        preparedMixRole = "";
        heardOriginal = false;
        heardEdit = false;
        heardSound = false;
        notice = "";
        status = "review_required";
    }

    function focusClip(index: int): bool {
        const row = clipRows[index];
        if (!row || (index === focusedClip && !batchAudition))
            return false;
        if (row.error) {
            notice = row.error;
            return false;
        }
        let preview = row.preview;
        if (dialogueBatch) {
            const result = waveExternalAudioEdit.dialoguePreview([row.preview.batch_index], savedMix);
            if (!result.proposed_mix) {
                notice = result.error;
                return false;
            }
            preview = Object.assign({}, row.preview, result);
        } else {
            const candidate = AssistantEdits.projectAssembly(workspace, [row.gain]);
            if (!candidate)
                return false;
            const end = Math.min(row.end, row.start + 10000);
            preview = {proposed_mix: candidate, start_ms: row.start, end_ms: end, audition_duration_ms: end - row.start};
        }
        stopAudition();
        batchAudition = false;
        focusedClip = index;
        preparedMixRole = "";
        notice = "";
        mixReview = preview;
        heardOriginal = row.heardOriginal;
        heardEdit = row.heardEdit;
        return true;
    }

    function previewIncludedDialogue(): bool {
        if (!dialogueBatch || !ready || !includedClips.length)
            return false;
        const result = waveExternalAudioEdit.dialoguePreview(includedClips.map(row => row.preview.batch_index), savedMix);
        if (!result.proposed_mix) {
            stopAudition();
            notice = result.error;
            return false;
        }
        const start = Math.min(...includedClips.map(row => row.start));
        const end = Math.max(...includedClips.map(row => row.end));
        stopAudition();
        preparedMixRole = "";
        batchCueMillis = 0;
        notice = "";
        mixReview = {proposed_mix: result.proposed_mix, start_ms: start, end_ms: end, audition_duration_ms: end - start};
        batchAudition = true;
        return true;
    }

    function jumpToBatchRepair(index: int): void {
        const row = includedClips[index];
        if (!batchAudition || !row || preparingMix)
            return;
        batchCueMillis = Math.max(0, row.start - 500 - mixStartMillis);
        if (materialPlayer.active && playingRole)
            materialPlayer.seek(batchCueMillis);
    }

    function setIncluded(index: int, included: bool): void {
        updateClipRow(index, {included: included});
        if (!batchAudition)
            return;
        if (!previewIncludedDialogue()) {
            const first = clipRows.findIndex(row => !row.error);
            if (first >= 0) focusClip(first);
        }
    }

    function updateClipRow(index: int, changes: var): void {
        if (!clipRows[index])
            return;
        const rows = clipRows.slice();
        rows[index] = Object.assign({}, rows[index], changes);
        clipRows = rows;
    }

    function report(state: string, result: var): void {
        if (!proposal)
            return;
        if (proposal.assistant_id) {
            if (state === "applied" || state === "dismissed")
                waveAssistant.resolve(proposal.assistant_id, state, result && result.applied_clip_ids || [],
                    result && result.applied_dialogue_ranges || []);
        } else {
            waveExternalMcp.report(proposal.job_id, state, result || ({}));
        }
    }

    function audition(role: string, path: string): void {
        if (!ready || (!path && !mixReview) || preparingMix)
            return;
        const stop = materialPlayer.active && playingRole === role;
        const compare = materialPlayer.active && playingRole && playingRole !== "sound" && role !== "sound";
        const position = compare ? materialPlayer.position : batchAudition ? batchCueMillis : 0;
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
            if (mixReview && preparedMixRole && waveProposalMix.updatePreviewMix(revision, false)) {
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
        if (shell.dialogueValidation)
            materialPlayer.armFirstDeviceReadTiming();
        if (!waveProposalMix.playPreview(auditionStartMillis)) {
            notice = waveProposalMix.errorText;
            playingRole = "";
        }
    }

    function adopt(): void {
        if (!ready || !auditioned || preparingMix || !shell.flushDrafts())
            return;
        stopAudition();
        if (dialogueBatch) {
            if (!shell.assistantProposalIsCurrent(proposal.assistant_id, proposal.draft)) {
                notice = qsTr("The project changed. Ask again before applying the edit.");
                return;
            }
            status = "applying";
            if (!waveExternalAudioEdit.acceptDialogue(includedClips.map(row => row.preview.batch_index)))
                status = "review_required";
            return;
        }
        if (mixReview) {
            const applied = clipRows.length
                ? shell.adoptAssistantClipGains(proposal.assistant_id, proposal.draft, includedClips.map(row => row.gain.clip_id))
                : shell.adoptAssistantVolume(proposal.assistant_id, proposal.draft);
            if (!applied) {
                notice = qsTr("The project changed. Ask again before applying the edit.");
                return;
            }
            proposal = null;
            mixReview = null;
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
        if (!mixReview || dialogueBatch) waveExternalAudioEdit.discard();
        mixReview = null;
        close();
    }

    function range(start: int, end: int): string {
        return `${Timecode.format(start)} – ${Timecode.format(end)}`;
    }

    function operationSummary(): string {
        if (batchAudition)
            return qsTr("Selected repairs");
        const row = clipRows[focusedClip];
        if (row && row.gain)
            return qsTr("Clip gain %1 dB").arg(row.gain.value / 100);
        if (mixReview && !dialogueBatch)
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
            if (!review.ready || review.batchAudition || materialPlayer.position <= review.auditionStartMillis || materialPlayer.errorText)
                return;
            if (review.playingRole === "edit") {
                const editStart = review.listeningToMix ? review.details.start_ms - review.mixStartMillis : 0;
                if (!review.heardEdit && materialPlayer.position > editStart && review.auditionStartMillis < editStart + review.details.audition_duration_ms) {
                    review.heardEdit = true;
                    review.updateClipRow(review.focusedClip, {heardEdit: true});
                }
            }
            if (review.playingRole === "original" && !review.heardOriginal
                && (!review.dialogueBatch || materialPlayer.position > review.details.start_ms - review.mixStartMillis)) {
                review.heardOriginal = true;
                review.updateClipRow(review.focusedClip, {heardOriginal: true});
            }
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
            if (!review.proposal || waveExternalAudioEdit.running || waveExternalAudioEdit.accepting)
                return;
            if (review.dialogueBatch) {
                if (waveExternalAudioEdit.error) {
                    review.notice = waveExternalAudioEdit.error;
                    review.status = review.mixReview ? "review_required" : "failed";
                } else if (review.status === "running") {
                    const previews = waveExternalAudioEdit.details.dialogue_rows;
                    if (!previews || !previews.length)
                        return;
                    review.clipRows = previews.map(item => {
                        const location = workspace.clipLocation(item.clip_id);
                        const track = workspace.tracks[location.trackIndex];
                        return {preview: item, title: track.name + " / " + workspace.sourceName(track.clips[location.clipIndex]),
                            start: item.start_ms, end: item.end_ms, error: item.error || "",
                            included: !item.error, heardOriginal: false, heardEdit: false};
                    }).sort((a, b) => a.start - b.start);
                    const first = review.clipRows.findIndex(row => !row.error);
                    if (first >= 0 && review.focusClip(first))
                        review.status = "review_required";
                    else
                        review.status = "failed";
                }
                return;
            }
            if (review.mixReview)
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
        mixReview = null;
        preparedMixRole = "";
        focusedClip = -1;
        clipRows = [];
        dialogueBatch = false;
        batchAudition = false;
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
                : review.dialogueBatch ? qsTr("Listen to each repair in context. Audition the checked repairs together before applying.")
                : review.clipRows.length ? qsTr("Choose the clips to apply. Listen to both mixes for each included clip.")
                : review.listeningToMix ? qsTr("Compare the edit with the other tracks and bus effects in place.")
                : qsTr("Audition the candidates, then apply the proposal together.")
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }
        ListView {
            id: reviewClips
            visible: review.clipRows.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(contentHeight, 144)
            model: review.clipRows
            clip: true
            ScrollBar.vertical: ScrollBar { }
            delegate: RowLayout {
                required property int index
                required property var modelData
                width: reviewClips.width - Theme.spaceSm
                EchoCheckBox {
                    checked: modelData.included
                    enabled: !modelData.error && !review.accepting
                    Accessible.name: review.dialogueBatch ? qsTr("Include repair at %1").arg(Timecode.format(modelData.start))
                        : qsTr("Include %1").arg(modelData.title)
                    onToggled: review.setIncluded(index, checked)
                }
                EchoButton {
                    Layout.fillWidth: true
                    text: modelData.title
                    compact: true
                    ghost: true
                    selected: !review.batchAudition && review.focusedClip === index
                    enabled: !review.accepting
                    onClicked: review.focusClip(index)
                }
                Label {
                    text: Timecode.format(modelData.start)
                    color: Theme.textMuted
                }
                Label {
                    text: modelData.error ? qsTr("Unavailable") : qsTr("Auditioned")
                    visible: !!modelData.error || (modelData.heardOriginal && modelData.heardEdit)
                    color: modelData.error ? Theme.warningText : Theme.textSecondary
                }
            }
        }
        RowLayout {
            visible: review.dialogueBatch && review.ready && review.includedClips.length > 0
            Layout.fillWidth: true
            EchoButton {
                objectName: "auditionSelectedDialogue"
                text: qsTr("Audition selected repairs")
                compact: true
                selected: review.batchAudition
                enabled: !review.preparingMix && !review.accepting
                onClicked: review.previewIncludedDialogue()
            }
            EchoComboBox {
                id: batchJump
                Layout.fillWidth: true
                visible: review.batchAudition
                enabled: !review.preparingMix
                Accessible.name: qsTr("Jump to a repair")
                model: [qsTr("Jump to a repair"), ...review.includedClips.map(row => Timecode.format(row.start))]
                onActivated: index => {
                    if (index > 0) review.jumpToBatchRepair(index - 1);
                    currentIndex = 0;
                }
            }
        }
        EchoSegmentedControl {
            visible: review.mixAvailable && review.ready && !review.mixReview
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
            visible: review.ready && review.listeningToMix && (!!review.details.denoise || !!review.mixReview)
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
                visible: !!modelData.path || (!!review.mixReview && modelData.roleName !== "sound")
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
                    enabled: review.ready && !review.preparingMix && (!!modelData.path || !!review.mixReview)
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
            visible: review.ready && (!!review.details.edited_path || !!review.mixReview)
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
