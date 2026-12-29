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
    property string isolatedRole: ""
    readonly property string playingRole: mixAudition.playingRole === "candidate" ? "edit"
        : mixAudition.playingRole || isolatedRole
    property real auditionStartMillis: 0
    readonly property real activeAuditionStartMillis: mixAudition.playingRole ? mixAudition.activeStartMillis : auditionStartMillis
    property string targetLabel: ""
    property var savedMix: null
    property var mixReview: null
    property var mixImpact: null
    property var fullImpactToRestore: null
    property bool measuringFullImpact: false
    property int tailCueMillis: -1
    property int tailEndMillis: 0
    property var clipRows: []
    property bool dialogueBatch: false
    property var pendingDialogueState: null
    property var saveAfterKeeping: null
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
    readonly property var scene: mixReview?.scene || null
    readonly property bool ready: status === "review_required"
    readonly property bool canKeepDialogueReview: dialogueBatch && ready && !!proposal
    readonly property bool canLeaveDialoguePreparation: dialogueBatch && (status === "running" || status === "failed")
    readonly property bool running: waveExternalAudioEdit.running
    readonly property bool accepting: waveExternalAudioEdit.accepting
    readonly property bool auditioned: clipRows.length
        ? includedClips.length > 0 && includedClips.every(row => row.heardOriginal && row.heardEdit)
        : details.replace_sound ? listeningToMix && heardOriginal && heardEdit
        : mixReview || (details.denoise && listeningToMix) ? heardOriginal && heardEdit
        : (!details.edited_path || heardEdit) && (!details.sound_path || heardSound)
    readonly property bool mixAvailable: !!savedMix && !!details.proposed_mix
    readonly property bool listeningToMix: mixAvailable && compareMix
    readonly property var mixImpactEdits: dialogueBatch
        ? (batchAudition ? includedClips : [clipRows[focusedClip]])
            .filter(row => !!row).map(row => ({start_ms: row.start, end_ms: row.end}))
        : scene ? [{start_ms: scene.start_ms, end_ms: scene.end_ms}]
        : details.denoise ? [{start_ms: details.start_ms, end_ms: details.end_ms}] : []
    readonly property bool hasTimeEffects: [savedMix, details.proposed_mix].some(mix =>
        !!mix && [...mix.tracks, ...(mix.buses || [])].some(strip =>
            (strip.inserts || []).some(insert => insert.enabled && (insert.kind === "reverb" || insert.kind === "delay"))))
    readonly property bool impactReachesAuditionEdge: !!mixImpact && !mixImpact.unavailable && !mixImpact.project_wide
        && mixImpact.outside.some(span => span.start_frame === mixImpact.window_start_frame
            || span.end_frame === mixImpact.window_end_frame)
    readonly property bool hasTailCue: !!mixImpact && !!mixImpact.project_wide && mixImpact.tail_cue_frame !== undefined
    readonly property bool preparingMix: !!mixAudition.pendingRole
        || (!!mixAudition.playingRole && materialPlayer.buffering)
    readonly property bool seamContext: !!details.denoise || !!details.replace_sound || dialogueBatch
    readonly property real mixStartMillis: seamContext ? Math.max(0, details.start_ms - 500) : details.start_ms || 0
    readonly property real mixEndMillis: seamContext
        ? Math.min(workspace.durationMillis, details.start_ms + details.audition_duration_ms + 500)
        : (details.start_ms || 0) + (details.audition_duration_ms || 0)
    readonly property real auditionDurationMillis: listeningToMix
        ? (tailEndMillis || mixEndMillis) - mixStartMillis : details.audition_duration_ms || 0
    readonly property real editStartInAudition: listeningToMix ? (details.start_ms || 0) - mixStartMillis : 0
    readonly property real editEndInAudition: editStartInAudition + (details.audition_duration_ms || 0)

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
    WaveHandoffMixAudition {
        id: mixAudition
        renderer: waveProposalMix
        transport: materialPlayer
        // A clipped audition starts a fresh 24-bit dither sequence. Show the
        // scene tail from the complete export pass so its last frame is stable.
        editedRanges: review.scene || review.mixImpact ? [] : review.mixImpactEdits
        onFailed: message => review.notice = message
        onImpactMeasured: impact => {
            if (!review.mixImpact || !review.mixImpact.project_wide)
                review.mixImpact = impact;
        }
    }
    Connections {
        target: waveProposalImpact
        function onPreviewImpactMeasured(impact): void {
            if (!review.measuringFullImpact)
                return;
            review.measuringFullImpact = false;
            review.fullImpactToRestore = null;
            if (impact.unavailable)
                review.notice = qsTr("The full mix impact could not be measured.");
            else
                review.mixImpact = impact;
        }
        function onStateChanged(): void {
            if (review.measuringFullImpact && !waveProposalImpact.running && waveProposalImpact.errorText) {
                review.measuringFullImpact = false;
                review.fullImpactToRestore = null;
                review.notice = waveProposalImpact.errorText;
            }
        }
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
        invalidateMixImpact();
        savedMix = workspace.clone(workspace.document);
        compareMix = true;
        targetLabel = pinned.title;
        status = "running";
        notice = "";
        heardOriginal = false;
        heardEdit = false;
        heardSound = false;
        isolatedRole = "";
        shell.requestActivate();
        open();
        waveExternalAudioEdit.requestPlan(pinned.request, pinned.source, pinned.plan, savedMix, pinned.jobId, inferencePrefs.runtimeEndpoint);
        return true;
    }

    function presentDialogue(id: string, draft: var, saved: var, proposalRevision: real): bool {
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
        proposal = Object.assign({}, proposal, {base_revision: proposalRevision});
        dialogueBatch = true;
        if (!waveExternalAudioEdit.requestDialogue(jobs, savedMix, inferencePrefs.runtimeEndpoint, saved ? id : "")) {
            proposal = null;
            savedMix = null;
            status = "";
            dialogueBatch = false;
            return false;
        }
        pendingDialogueState = saved;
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

    function presentScene(id: string, draft: var, candidate: var): bool {
        if (visible || !workspace.hasDocument)
            return false;
        const plan = draft.edits[0].plan;
        const start = Math.max(0, plan.start_ms - 600);
        const end = Math.min(workspace.durationMillis, plan.end_ms + 2 * plan.room_decay_ms + 500);
        startMixReview(id, draft, qsTr("Wall-to-room transition"));
        mixReview = {proposed_mix: candidate, start_ms: start, end_ms: end,
            audition_duration_ms: end - start, scene: plan};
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
        invalidateMixImpact();
        targetLabel = label;
        compareMix = true;
        heardOriginal = false;
        heardEdit = false;
        heardSound = false;
        notice = "";
        status = "review_required";
    }

    function focusClip(index: int): bool {
        const row = clipRows[index];
        if (!ready || accepting || !row || (index === focusedClip && !batchAudition))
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
        invalidateMixImpact();
        focusedClip = index;
        notice = "";
        mixReview = preview;
        heardOriginal = row.heardOriginal;
        heardEdit = row.heardEdit;
        restoreFullImpact();
        return true;
    }

    function previewIncludedDialogue(cue: var): bool {
        if (!dialogueBatch || !ready || !includedClips.length)
            return false;
        const previousCue = cue === undefined ? batchCueRange() : cue;
        const result = waveExternalAudioEdit.dialoguePreview(includedClips.map(row => row.preview.batch_index), savedMix);
        if (!result.proposed_mix) {
            stopAudition();
            notice = result.error;
            return false;
        }
        const start = Math.min(...includedClips.map(row => row.start));
        const end = Math.max(...includedClips.map(row => row.end));
        stopAudition();
        invalidateMixImpact();
        notice = "";
        mixReview = {proposed_mix: result.proposed_mix, start_ms: start, end_ms: end, audition_duration_ms: end - start};
        batchAudition = true;
        const retained = includedClips.find(row => matchesDialogueRange(row, previousCue));
        batchCueMillis = retained ? batchOffsetFor(retained) : 0;
        restoreFullImpact();
        return true;
    }

    function jumpToBatchRepair(index: int): void {
        const row = includedClips[index];
        if (!ready || !batchAudition || !row || accepting)
            return;
        batchCueMillis = batchOffsetFor(row);
        if (tailEndMillis) {
            const role = mixAudition.pendingRole || mixAudition.playingRole;
            stopAudition();
            if (role) audition(role === "candidate" ? "edit" : role, "");
            return;
        }
        mixAudition.seek(batchCueMillis);
    }

    function measureFullImpact(saved: var): void {
        if (!ready || !listeningToMix || measuringFullImpact || !mixImpactEdits.length)
            return;
        notice = "";
        fullImpactToRestore = saved && saved.portable_key ? saved : fullImpactToRestore;
        measuringFullImpact = true;
        waveProposalImpact.measureHandoffImpact(savedMix, details.proposed_mix, mixImpactEdits,
            mixEndMillis, dialogueBatch, fullImpactToRestore || ({}));
    }

    function cancelFullImpact(): void {
        if (!measuringFullImpact)
            return;
        measuringFullImpact = false;
        waveProposalImpact.cancel();
    }

    function invalidateMixImpact(): void {
        cancelFullImpact();
        mixImpact = null;
        fullImpactToRestore = null;
    }

    function restoreFullImpact(): void {
        if (!ready || !listeningToMix || !mixImpactEdits.length)
            return;
        const cached = waveProposalImpact.cachedHandoffImpact(savedMix, details.proposed_mix, mixImpactEdits, mixEndMillis);
        if (cached.project_wide)
            mixImpact = cached;
    }

    function fullImpactSourcesAreCurrent(): bool {
        const receipt = mixImpact && mixImpact.measurement_id;
        if (!receipt || waveProposalImpact.handoffImpactIsCurrent(receipt))
            return true;
        invalidateMixImpact();
        stopAudition();
        return false;
    }

    Timer {
        running: review.visible && !!review.mixImpact && !!review.mixImpact.measurement_id
        interval: 1000
        repeat: true
        onTriggered: review.fullImpactSourcesAreCurrent()
    }

    Connections {
        target: workspace
        function onDocumentChanged(): void {
            if (!review.savedMix || (review.status !== "running" && !review.ready)
                || (!review.dialogueBatch && !review.details.denoise && !review.scene))
                return;
            const current = workspace.document;
            const pinned = review.savedMix;
            if (current && current.revisionId === pinned.revisionId
                && workspace.authoredJson(current) === workspace.authoredJson(pinned)
                && JSON.stringify(current.clipSources || []) === JSON.stringify(pinned.clipSources || []))
                return;
            review.invalidateMixImpact();
            waveProposalImpact.clearHandoffImpactCache();
            review.stopAudition();
            review.status = "failed";
            review.notice = qsTr("The project changed. Ask again before applying the edit.");
        }
    }

    function auditionImpactTail(): void {
        if (!ready || !listeningToMix || preparingMix || !hasTailCue || !fullImpactSourcesAreCurrent())
            return;
        const cue = Math.floor(mixImpact.tail_cue_frame / 48);
        const end = Math.ceil(Math.max(...mixImpact.outside.map(span => span.end_frame)) / 48);
        stopAudition();
        tailCueMillis = cue;
        tailEndMillis = Math.min(workspace.durationMillis, Math.max(end + 500, cue + 5000));
        audition("original", "");
    }

    function setIncluded(index: int, included: bool): void {
        if (!ready || accepting)
            return;
        const cue = batchCueRange();
        updateClipRow(index, {included: included});
        if (!batchAudition)
            return;
        if (!previewIncludedDialogue(cue)) {
            invalidateMixImpact();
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

    function dialogueRange(row: var): var {
        return {clip_id: row.preview.clip_id, start_ms: row.start, end_ms: row.end};
    }

    function matchesDialogueRange(row: var, range: var): bool {
        return !!range && row.preview.clip_id === range.clip_id
            && row.start === range.start_ms && row.end === range.end_ms;
    }

    function batchOffsetFor(row: var): real {
        return Math.max(0, row.start - 500 - mixStartMillis);
    }

    function batchCueRange(): var {
        const row = batchAudition ? includedClips.find(item => batchOffsetFor(item) === batchCueMillis) : null;
        return row ? dialogueRange(row) : null;
    }

    function restoreDialogueReview(previews: var): void {
        const saved = pendingDialogueState;
        pendingDialogueState = null;
        clipRows = previews.map(item => {
            const location = workspace.clipLocation(item.clip_id);
            const track = workspace.tracks[location.trackIndex];
            const row = {preview: item, title: track.name + " / " + workspace.sourceName(track.clips[location.clipIndex]),
                start: item.start_ms, end: item.end_ms, error: item.error || "",
                included: false, heardOriginal: false, heardEdit: false};
            row.included = !row.error && (!saved || saved.checked.some(range => matchesDialogueRange(row, range)));
            return row;
        }).sort((a, b) => a.start - b.start);
        const focus = saved ? clipRows.findIndex(row => !row.error && matchesDialogueRange(row, saved.focus)) : -1;
        const first = focus >= 0 ? focus : clipRows.findIndex(row => !row.error);
        status = "review_required";
        if (first < 0 || !focusClip(first)) {
            status = "failed";
            return;
        }
        const batchRestored = saved && saved.batch && previewIncludedDialogue(saved.cue);
        if (saved && saved.impact && includedClips.length === saved.checked.length
            && (saved.batch ? batchRestored : focus >= 0))
            measureFullImpact(saved.impact);
    }

    function keepDialogueReview(saveAs: var): bool {
        if (!canKeepDialogueReview)
            return false;
        if (!shell.assistantProposalIsCurrent(proposal.assistant_id, proposal.draft)) {
            notice = qsTr("The project changed. Ask again before applying the edit.");
            return false;
        }
        // Carry a previous measurement through a second save while its inputs
        // are still being checked. Reopening still validates that receipt.
        const completed = mixImpact && mixImpact.portable_key && fullImpactSourcesAreCurrent()
            ? mixImpact : fullImpactToRestore;
        const impact = completed ? Object.assign({}, completed) : null;
        if (impact) {
            delete impact.measurement_id;
            delete impact.preparation_ms;
            delete impact.scan_ms;
            delete impact.reused_sources;
            delete impact.restored;
        }
        cancelFullImpact();
        const cue = batchCueRange();
        stopAudition();
        saveAfterKeeping = typeof saveAs === "boolean" ? saveAs : null;
        status = "keeping";
        if (!waveExternalAudioEdit.keepDialogueReview(proposal.assistant_id, {
            checked: includedClips.map(dialogueRange),
            focus: focusedClip >= 0 ? dialogueRange(clipRows[focusedClip]) : null,
            cue: cue,
            proposal_revision_id: proposal.base_revision,
            batch: batchAudition, selection: shell.assistantReviewSelection(), impact: impact
        })) {
            saveAfterKeeping = null;
            status = "review_required";
            return false;
        }
        return true;
    }

    function report(state: string, result: var): void {
        if (!proposal)
            return;
        if (proposal.assistant_id) {
            if (state === "applied" || state === "dismissed")
                shell.resolveAssistantReview(proposal.assistant_id, proposal.draft, state, result);
        } else {
            waveExternalMcp.report(proposal.job_id, state, result || ({}));
        }
    }

    function audition(role: string, path: string): void {
        const useMix = listeningToMix && role !== "sound";
        if (!ready || (!path && !useMix) || (tailEndMillis && !fullImpactSourcesAreCurrent()))
            return;
        const stop = materialPlayer.active && playingRole === role && !mixAudition.switchingRole;
        const compare = materialPlayer.active && playingRole && playingRole !== "sound" && role !== "sound";
        const position = compare ? materialPlayer.position : tailCueMillis >= 0 ? tailCueMillis - mixStartMillis
            : batchAudition ? batchCueMillis : 0;
        if (stop) {
            stopAudition();
            return;
        }
        notice = "";
        if (useMix) {
            const replayReplacement = details.replace_sound && position >= editEndInAudition
                && !(role === "edit" ? heardEdit : heardOriginal);
            auditionStartMillis = position < auditionDurationMillis && !replayReplacement ? position : 0;
            if (isolatedRole || replayReplacement)
                stopAudition();
            const end = tailEndMillis || mixEndMillis;
            mixAudition.play(role === "edit" ? "candidate" : "original", savedMix, details.proposed_mix,
                mixStartMillis, end, end, mixStartMillis + auditionStartMillis, tailEndMillis > 0);
        } else {
            auditionStartMillis = position < auditionDurationMillis ? position : 0;
            stopAudition();
            isolatedRole = role;
            materialPlayer.play(path, auditionStartMillis, role === "sound" ? details.sound_duration_ms : 0);
        }
    }

    function stopAudition(): void {
        const ownsMix = !!mixAudition.firstRole;
        tailCueMillis = -1;
        tailEndMillis = 0;
        isolatedRole = "";
        mixAudition.stop();
        if (!ownsMix)
            materialPlayer.stop();
    }

    function adopt(): void {
        if (!ready || !auditioned || preparingMix || !shell.flushDrafts())
            return;
        cancelFullImpact();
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
            status = "applying";
            const applied = scene
                ? shell.adoptAssistantScene(proposal.assistant_id, proposal.draft, mixReview.proposed_mix)
                : clipRows.length
                ? shell.adoptAssistantClipGains(proposal.assistant_id, proposal.draft, includedClips.map(row => row.gain.clip_id))
                : shell.adoptAssistantVolume(proposal.assistant_id, proposal.draft);
            if (!applied) {
                status = "review_required";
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

    function closeReview(discardProposal: bool): void {
        if (accepting || status === "keeping" || (!discardProposal && !canLeaveDialoguePreparation))
            return;
        cancelFullImpact();
        if (discardProposal && proposal && (status !== "failed" || proposal.assistant_id))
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

    function mixImpactText(): string {
        if (measuringFullImpact)
            return qsTr("Measuring the full 24-bit mix… %1%").arg(Math.floor(waveProposalImpact.progress * 100));
        if (!mixImpact && scene)
            return qsTr("Measure the full mix to locate the reverberation tail.");
        if (!mixImpact)
            return mixAudition.firstRole ? qsTr("Measuring the mix impact…")
                : qsTr("Audition the mix to measure differences beyond the edit.");
        if (mixImpact.unavailable)
            return qsTr("Mix impact could not be measured for this audition.");
        if (!mixImpact.outside_frames)
            return qsTr("The audition window contains only edited time.");
        if (!mixImpact.outside.length)
            return mixImpact.project_wide ? qsTr("In the 24-bit export, mix differences stay within the edit.")
                : qsTr("In this 24-bit audition render, mix differences stay within the edit.");
        const spans = mixImpact.outside.map(span => range(
            Math.floor(span.start_frame / 48), Math.ceil(span.end_frame / 48)));
        if (mixImpact.project_wide) {
            const description = qsTr("24-bit export differences outside the edit %1").arg(spans.join(" · "));
            return mixImpact.outside.some(span => span.end_frame === mixImpact.window_end_frame)
                ? description + "\n" + qsTr("A difference reaches the end of the project.") : description;
        }
        const description = qsTr("24-bit audition differences outside the edit %1").arg(spans.join(" · "));
        return impactReachesAuditionEdge
            ? description + "\n" + qsTr("A difference reaches the edge of the listening window.") : description;
    }

    function operationSummary(): string {
        if (batchAudition)
            return qsTr("Selected repairs");
        const row = clipRows[focusedClip];
        if (row && row.gain)
            return qsTr("Clip gain %1 dB").arg(row.gain.value / 100);
        if (scene)
            return qsTr("Doorway %1").arg(range(scene.opening_ms, scene.arrival_ms));
        if (mixReview && !dialogueBatch)
            return qsTr("Volume automation");
        if (details.replacement_asset_id) {
            const material = workspace.libraryAssets.find(asset => asset.id === details.replacement_asset_id);
            return qsTr("Replacement · %1").arg(SoundSemantics.sourceTitle(material) || qsTr("Project material"));
        }
        if (details.replace_sound)
            return qsTr("Generated replacement");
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
            const start = review.activeAuditionStartMillis;
            if (!review.ready || review.batchAudition || materialPlayer.position <= start || materialPlayer.errorText)
                return;
            const scene = review.scene;
            const heardEditRange = scene
                ? materialPlayer.position >= scene.arrival_ms - review.mixStartMillis
                    && start <= scene.opening_ms - review.mixStartMillis
                : materialPlayer.position > review.editStartInAudition && start < review.editEndInAudition;
            if (review.playingRole === "edit" && !review.heardEdit && heardEditRange) {
                review.heardEdit = true;
                review.updateClipRow(review.focusedClip, {heardEdit: true});
            }
            if (review.playingRole === "original" && !review.heardOriginal
                && ((!review.seamContext && !scene) || heardEditRange)) {
                review.heardOriginal = true;
                review.updateClipRow(review.focusedClip, {heardOriginal: true});
            }
            if (review.playingRole === "sound") review.heardSound = true;
        }
    }

    Connections {
        target: waveExternalAudioEdit
        function onStateChanged(): void {
            if (!review.proposal || waveExternalAudioEdit.running || waveExternalAudioEdit.accepting)
                return;
            if (review.dialogueBatch) {
                if (waveExternalAudioEdit.error) {
                    review.saveAfterKeeping = null;
                    review.notice = waveExternalAudioEdit.error;
                    review.status = review.mixReview ? "review_required" : "failed";
                } else if (review.status === "running") {
                    const previews = waveExternalAudioEdit.details.dialogue_rows;
                    if (!previews || !previews.length)
                        return;
                    review.restoreDialogueReview(previews);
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
        function onDialogueReviewKept(): void {
            review.proposal = null;
            review.status = "";
            shell.projectDirty = true;
            review.close();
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
        invalidateMixImpact();
        waveProposalImpact.clearHandoffImpactCache();
        focusedClip = -1;
        clipRows = [];
        dialogueBatch = false;
        pendingDialogueState = null;
        batchAudition = false;
        const saveAs = saveAfterKeeping;
        saveAfterKeeping = null;
        if (typeof saveAs === "boolean")
            Qt.callLater(() => shell.saveProject(saveAs));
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
            BusyIndicator { visible: review.running || review.accepting || review.preparingMix || review.measuringFullImpact; running: visible; implicitWidth: 22; implicitHeight: 22 }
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
            text: review.status === "keeping" ? qsTr("Saving the review…")
                : review.running ? qsTr("Preparing the requested edits…")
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
                    objectName: "includeDialogueRepair-" + index
                    checked: modelData.included
                    enabled: review.ready && !modelData.error && !review.accepting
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
                    enabled: review.ready && !review.accepting
                    onClicked: review.focusClip(index)
                }
                Label {
                    text: review.dialogueBatch ? review.range(modelData.start, modelData.end) : Timecode.format(modelData.start)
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
                objectName: "jumpToDialogueRepair"
                Layout.fillWidth: true
                visible: review.batchAudition
                enabled: review.ready && !review.accepting
                Accessible.name: qsTr("Jump to a repair")
                model: [qsTr("Jump to a repair"), ...review.includedClips.map(row => Timecode.format(row.start))]
                onActivated: index => {
                    if (index > 0) review.jumpToBatchRepair(index - 1);
                    currentIndex = 0;
                }
            }
        }
        EchoSegmentedControl {
            visible: review.mixAvailable && review.ready && !review.mixReview && !review.details.replace_sound
            model: [qsTr("Project mix"), qsTr("Isolated clip")]
            currentIndex: review.compareMix ? 0 : 1
            onActivated: index => {
                if (review.compareMix === (index === 0))
                    return;
                review.stopAudition();
                review.compareMix = index === 0;
                if (review.details.denoise) {
                    review.heardOriginal = false;
                    review.heardEdit = false;
                }
                review.notice = "";
            }
        }
        Label {
            Layout.fillWidth: true
            visible: review.ready && review.listeningToMix && (review.seamContext || !!review.mixReview)
            text: qsTr("Listening window %1").arg(review.range(review.tailEndMillis ? review.tailCueMillis
                : review.mixStartMillis, review.tailEndMillis || review.mixEndMillis))
            color: Theme.textMuted
        }
        ScrollView {
            id: impactPanel
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(96, impactLabel.implicitHeight)
            visible: review.ready && review.listeningToMix && review.mixImpactEdits.length > 0
            contentWidth: availableWidth
            clip: true
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            Label {
                id: impactLabel
                objectName: "mixImpactSummary"
                width: impactPanel.availableWidth
                text: review.mixImpactText()
                textFormat: Text.PlainText
                color: Theme.textSecondary
                wrapMode: Text.Wrap
            }
        }
        RowLayout {
            visible: impactPanel.visible && (review.measuringFullImpact || review.hasTailCue
                || (!(review.mixImpact && review.mixImpact.project_wide)
                    && (review.hasTimeEffects || review.impactReachesAuditionEdge)))
            Layout.fillWidth: true
            EchoButton {
                objectName: "measureFullMixImpact"
                visible: !review.hasTailCue
                enabled: review.measuringFullImpact || !review.accepting
                compact: true
                ghost: true
                text: review.measuringFullImpact ? qsTr("Cancel measurement") : qsTr("Measure full mix impact")
                onClicked: {
                    if (review.measuringFullImpact) review.cancelFullImpact();
                    else review.measureFullImpact();
                }
            }
            EchoButton {
                objectName: "auditionMixTail"
                visible: review.hasTailCue
                enabled: !review.preparingMix && !review.accepting
                compact: true
                ghost: true
                text: review.hasTailCue ? qsTr("Audition tail from %1").arg(
                    Timecode.format(Math.floor(review.mixImpact.tail_cue_frame / 48))) : ""
                onClicked: review.auditionImpactTail()
            }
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
                id: auditionRow
                required property var modelData
                readonly property bool mixRow: modelData.roleName !== "sound" && review.listeningToMix
                Layout.fillWidth: true
                visible: mixRow || (!!modelData.path && !review.details.replace_sound)
                Label {
                    Layout.fillWidth: true
                    text: modelData.label
                    textFormat: Text.PlainText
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
                    enabled: review.ready && (auditionRow.mixRow || (!!modelData.path && !review.preparingMix))
                    onClicked: review.audition(modelData.roleName, modelData.path)
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: (!!review.details.edited_path || !!review.details.replace_sound)
                && review.details.audition_duration_ms < review.details.end_ms - review.details.start_ms
            text: qsTr("Audition covers the first minute of the selection.")
            color: Theme.textMuted
            wrapMode: Text.Wrap
        }
        Label {
            Layout.fillWidth: true
            visible: review.ready && (!!review.details.edited_path || review.listeningToMix)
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
            EchoButton {
                objectName: "keepDialogueReview"
                text: qsTr("Keep review for later")
                ghost: true
                visible: review.dialogueBatch && (review.ready || review.status === "keeping")
                enabled: review.canKeepDialogueReview
                onClicked: review.keepDialogueReview()
            }
            EchoButton {
                objectName: "cancelDialoguePreparation"
                text: review.running ? qsTr("Cancel preparation") : qsTr("Close review")
                ghost: true
                visible: review.canLeaveDialoguePreparation
                onClicked: review.closeReview(false)
            }
            Item { Layout.fillWidth: true }
            EchoButton {
                text: qsTr("Dismiss proposal")
                ghost: true
                enabled: !review.accepting && review.status !== "keeping"
                onClicked: review.closeReview(true)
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
