//! Explicit Vox candidate review; the Rust owner admits media and advances
//! the exact saved assembly in one transaction. QML owns the Undo gesture.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import "Timecode.js" as Timecode

Popup {
    id: dialog
    required property var workspace
    required property var shell
    property bool standalone: false
    property string standalonePath: ""
    property var tasks: []
    property string taskId: ""
    property var reviewed: null
    property var reviewedSelection: null
    property string errorText: ""
    property string notice: ""
    property int page: 0
    property string renderingGuideFor: ""
    property bool launchAfterGuide: false
    readonly property string pendingMix: mixAudition.pendingRole
    readonly property string playingMix: mixAudition.playingRole
    readonly property int auditionMillis: mixAudition.timelineMillis
    readonly property var selectedTask: tasks.find(t => t.request.request_id === taskId) || null
    readonly property var modes: [
        {key: "overlay", label: qsTr("Overlay on a new track"), description: qsTr("The existing clips stay in place. The voice starts at the chosen time.")},
        {key: "replace", label: qsTr("Replace a range"), description: qsTr("Only the chosen track or clip is cut. A shorter voice leaves a gap.")},
        {key: "insert", label: qsTr("Insert and shift later audio"), description: qsTr("Clips crossing the anchor are split; later audio on every track moves right.")}
    ]
    readonly property string actionMode: modes[Math.max(0,modePicker.currentIndex)].key
    readonly property var targetTrack: workspace.tracks[trackPicker.currentIndex] || null
    readonly property var trackClip: {
        if (!targetTrack)
            return null;
        const selection = workspace.timelineEditSelection;
        const clipId = selection && selection.track_id === targetTrack.id ? selection.clip_id : workspace.selectedClipId;
        return targetTrack.clips.find(clip => clip.id === clipId) || null;
    }
    readonly property var startValue: Timecode.parse(startInput.text)
    readonly property var endValue: actionMode === "insert" ? startValue : Timecode.parse(endInput.text)
    readonly property bool rangeValid: !!targetTrack && startValue !== null && endValue !== null
        && startValue >= 0 && endValue <= workspace.durationMillis
        && (actionMode === "insert" ? startValue === endValue : endValue > startValue)
        && (actionMode !== "overlay" || workspace.tracks.length < workspace.trackLimit)
        && (!(actionMode === "replace" && selectedOnly.checked && trackClip)
            || startValue >= trackClip.timelineStartMillis && endValue <= trackClip.timelineStartMillis + trackClip.sourceEndMillis - trackClip.sourceStartMillis)
    readonly property bool canApply: !!reviewed && !shell.processing && (standalone
        ? (!workspace.hasDocument || rangeValid)
        : !!selectedTask && selectedTask.status === "returned" && workspace.hasDocument)
    parent: Overlay.overlay
    x: Math.round((parent.width-width)/2); y: Math.round((parent.height-height)/2)
    width: Math.min(760,parent.width-32); height: Math.min(660,parent.height-32)
    padding: 20; modal: true; dim: true; focus: true
    closePolicy: renderingGuideFor ? Popup.NoAutoClose : Popup.CloseOnEscape
    background: Rectangle { radius: 12; color: Theme.panelRaised; border.color: Theme.border }
    onClosed: { stopPreview(); reviewed = null; reviewedSelection = null; }
    Timer {
        interval: 1500; repeat: true
        running: dialog.opened && !dialog.standalone && dialog.page === 1
        onTriggered: dialog.refreshTasks(false)
    }
    Connections {
        target: waveCollaborationGuide
        function onStateChanged() {
            if (!dialog.renderingGuideFor || waveCollaborationGuide.running) return;
            const id = dialog.renderingGuideFor;
            dialog.renderingGuideFor = "";
            if (!waveCollaborationGuide.hasResult) {
                dialog.errorText = waveCollaborationGuide.errorText || qsTr("The reference mix was not saved.");
                return;
            }
            const published = voxDubbing.reference(id, true);
            if (published.error) {
                dialog.errorText = published.error;
                return;
            }
            if (dialog.launchAfterGuide) dialog.launchSelected();
        }
    }
    MediaPlayer {
        id: preview
        audioOutput: AudioOutput { volume: 0.8 }
        onErrorOccurred: dialog.errorText = qsTr("The returned voice could not be played.")
    }
    WaveHandoffMixAudition {
        id: mixAudition
        renderer: waveProposalMix
        transport: materialPlayer
        onFailed: message => dialog.errorText = message
    }
    function stopMix() { mixAudition.stop(); }
    function cancelTimingMix() {
        if (!renderingGuideFor) return;
        renderingGuideFor = "";
        launchAfterGuide = false;
        waveCollaborationGuide.cancel();
        notice = qsTr("Timing mix cancelled. You can still send the request.");
    }
    function stopPreview() { stopMix(); preview.stop(); preview.source = ""; }
    function candidateMix(original, mix) {
        const byClip = new Map(original.clipSources.map(source => [source.clipId, source]));
        const pinned = new Map();
        for (const track of original.tracks) {
            for (const clip of track.clips)
                pinned.set(clip.assetId + "/" + clip.adjustmentRevisionId, byClip.get(clip.id));
        }
        const sources = [];
        for (const track of mix.document.tracks) {
            for (const clip of track.clips) {
                if (clip.id === mix.source.clipId) {
                    sources.push(mix.source);
                } else {
                    const source = pinned.get(clip.assetId + "/" + clip.adjustmentRevisionId);
                    if (!source) return null;
                    sources.push(Object.assign({}, source, {clipId: clip.id}));
                }
            }
        }
        return Object.assign({}, original, mix.document, {clipSources: sources});
    }
    function auditionMix(role) {
        preview.stop();
        if (!reviewed || !reviewed.mix) return;
        const original = workspace.document;
        const mix = reviewed.mix;
        if (Number(original.revisionId) !== mix.revision_id) {
            errorText = qsTr("The timeline changed. Review the voice again.");
            return;
        }
        const request = reviewed.request;
        const start = Math.max(0, request.target.start_ms - 400);
        const end = Math.max(request.target.end_ms, request.target.start_ms + reviewed.manifest.duration_ms) + 400;
        const draft = candidateMix(original, mix);
        if (!draft && role === "candidate") {
            errorText = qsTr("A source for the returned mix could not be found.");
            return;
        }
        const originalEnd = Math.min(end, workspace.assemblyDuration(original));
        const candidateEnd = draft ? Math.min(end, workspace.assemblyDuration(draft)) : start;
        if ((role === "candidate" ? candidateEnd : originalEnd) <= start) return;
        errorText = "";
        mixAudition.play(role, original, draft || {}, start, originalEnd, candidateEnd, workspace.playheadMillis);
    }
    function clearReview() { stopPreview(); reviewed = null; reviewedSelection = null; }
    function resetTarget() {
        const selection = workspace.timelineEditSelection;
        const selectionTrack = selection ? workspace.tracks.findIndex(track => track.id === selection.track_id) : -1;
        const track = Math.max(0, selectionTrack >= 0 ? selectionTrack : workspace.selectedTrackIndex);
        trackPicker.currentIndex = Math.min(track,workspace.tracks.length-1);
        modePicker.currentIndex = 0;
        const chosen = workspace.selectedClip;
        const range = workspace.selectedTimeRange;
        let a = range ? range.start : chosen ? chosen.timelineStartMillis : Math.round(workspace.playheadMillis);
        let b = range ? range.end : chosen ? chosen.timelineStartMillis+chosen.sourceEndMillis-chosen.sourceStartMillis : Math.min(workspace.durationMillis,a+1000);
        if (a===b && b>0) a=Math.max(0,b-1000);
        startInput.text=Timecode.format(a); endInput.text=Timecode.format(b);
        selectedOnly.checked = !!selection;
    }
    function present(proposedText, scope): bool {
        if (!workspace.hasDocument || !shell.flushDrafts()) return false;
        standalone=false; standalonePath=""; errorText=""; notice=""; clearReview();
        workspace.stopPlayback(); materialPlayer.stop();
        resetTarget(); refreshTasks(false);
        voiceText.clear(); contextText.clear(); attachGuide.checked = false;
        page=tasks.some(t=>t.status==="returned" || t.status==="waiting") ? 1 : 0;
        if (typeof scope === "string") {
            if (scope === "project") {
                startInput.text = Timecode.format(0);
                endInput.text = Timecode.format(workspace.durationMillis);
            } else if (trackClip) {
                modePicker.currentIndex = 1;
            }
            voiceText.text = proposedText || "";
            page = 0;
        } else if (typeof proposedText === "string" && proposedText.length) {
            voiceText.text = proposedText; page = 0;
        }
        open();
        return true;
    }
    function presentStandalone(url) {
        standalone=true; standalonePath=voxDubbing.localPath(url);
        errorText=""; notice=""; clearReview(); page=0; resetTarget(); open();
        reviewSelection({request_id:null,standalone_path:standalonePath});
    }
    function placement() {
        if (!rangeValid) return null;
        return {project_id:workspace.document.id, revision_id:Number(workspace.document.revisionId),
            mode:actionMode,track_id:targetTrack.id,
            clip_id:actionMode==="replace" && selectedOnly.checked && trackClip ? trackClip.id : null,
            start_ms:startValue,end_ms:endValue};
    }
    function createRequestForCurrent(spec, text, context, launchNow, withGuide) {
        if (!shell.flushDrafts() || workspace.revisionConflict || !spec) {
            errorText=qsTr("Save the current project edit before requesting a voice."); return null;
        }
        // Flush may have advanced the revision. Always bind the displayed saved base.
        spec.project_id=workspace.document.id; spec.revision_id=Number(workspace.document.revisionId);
        const result=voxDubbing.create({placement:spec,text:text,context:context});
        if (result.error) {errorText=result.error;return null;}
        shell.projectDirty=true; clearReview(); notice=qsTr("Request saved. Return here after Vox sends the voice.");
        errorText=""; taskId=result.request.request_id; standalone=false; page=1; refreshTasks(false);
        if (withGuide && spec.end_ms > spec.start_ms) {
            const destination = voxDubbing.reference(taskId, false);
            if (destination.error) {
                errorText = destination.error;
                return result;
            }
            let revision = workspace.document;
            if (spec.mode === "replace") {
                revision = Object.assign({}, revision, {tracks:revision.tracks.map(track => {
                    if (track.id !== spec.track_id) return track;
                    if (!spec.clip_id) return Object.assign({}, track, {muted:true});
                    return Object.assign({}, track, {clips:track.clips.map(clip =>
                        clip.id === spec.clip_id ? Object.assign({}, clip, {muted:true}) : clip)});
                })});
            }
            renderingGuideFor = taskId;
            launchAfterGuide = launchNow;
            waveCollaborationGuide.renderReference(revision, destination.url, spec.start_ms, spec.end_ms);
        } else if (launchNow) {
            launchSelected();
        }
        return result;
    }
    function refreshTasks(clearError) {
        if (!workspace.hasDocument) return;
        const result=voxDubbing.tasks(workspace.document.id);
        if (result.error) {errorText=result.error;return;}
        tasks=result.tasks;
        if (!tasks.some(t=>t.request.request_id===taskId)) taskId=tasks.length?tasks[0].request.request_id:"";
        if (clearError) errorText="";
    }
    function launchSelected() {
        if (!taskId) return;
        const response=voxDubbing.launch(taskId);
        errorText=response.error||"";
        refreshTasks(false);
    }
    function cancelSelected() {
        if (!taskId) return;
        const response=voxDubbing.cancel(taskId);
        errorText=response.error||"";
        if (!response.error) {
            clearReview(); shell.projectDirty=true; notice=qsTr("Request cancelled. A late return cannot change this project.");
        }
        refreshTasks(false);
    }
    function reviewRequest(id) {
        taskId=id; refreshTasks(false);
        if (!shell.flushDrafts()) {errorText=qsTr("Save the current project edit before reviewing a voice.");return false;}
        return reviewSelection({request_id:id,standalone_path:null});
    }
    function reviewSelection(selection) {
        clearReview(); errorText="";
        const result=voxDubbing.review(selection);
        if (result.error) {errorText=result.error;return false;}
        reviewed=result; reviewedSelection=selection; preview.source=result.audioUrl;
        return true;
    }
    function applyReviewed() {
        if (!reviewed || !reviewedSelection || shell.processing || !shell.flushDrafts() || workspace.revisionConflict) {
            errorText=qsTr("Save the current project edit before applying a voice.");return null;
        }
        const target = workspace.hasDocument && standalone ? placement() : null;
        if (workspace.hasDocument && standalone && !target) {errorText=qsTr("Choose a valid track and time range.");return null;}
        const hadDocument=workspace.hasDocument;
        workspace.stopPlayback(); materialPlayer.stop(); stopPreview();
        const response=voxDubbing.apply({selection:reviewedSelection,manifest_hash:reviewed.manifest_hash,
            project_id:hadDocument?workspace.document.id:null,
            revision_id:hadDocument?Number(workspace.document.revisionId):null,placement:target,
            overlay_name:qsTr("Vox voice")});
        if (response.error) {errorText=response.error;refreshTasks(false);return null;}
        stopPreview(); shell.projectDirty=true;
        const revision=backend.soundAssembly(response.project_id);
        backend.refresh(); shell.refreshSources();
        if (!revision || revision.error) {
            errorText=qsTr("The voice was saved. Reopen the project to see the updated timeline.");clearReview();return response;
        }
        if (hadDocument) workspace.acceptClipRevision(revision);
        else workspace.loadRevision(revision);
        shell.multitrack=true;
        const location=workspace.clipLocation(response.clip_id);
        if (location) workspace.selectClip(location.trackIndex,response.clip_id);
        workspace.seekTo(workspace.selectedClip ? workspace.selectedClip.timelineStartMillis : 0);
        clearReview(); refreshTasks(false); close();
        return response;
    }
    function modeLabel(mode) { const item=modes.find(m=>m.key===mode);return item?item.label:mode; }
    function statusLabel(status) {
        switch(status) {
        case "waiting": return qsTr("Waiting for Vox");
        case "returned": return qsTr("Voice returned");
        case "applied": return qsTr("Applied");
        case "cancelled": return qsTr("Cancelled");
        case "stale": return qsTr("Project version changed");
        case "consumed": return qsTr("Already adopted or needs recovery");
        default: return qsTr("Task folder unavailable");
        }
    }
    function taskLabel(task) {
        const q=task.request;
        return modeLabel(q.mode)+" · "+Timecode.format(q.target.start_ms)+" · "+statusLabel(task.status);
    }

    contentItem: ColumnLayout {
        spacing: 12
        RowLayout {
            Layout.fillWidth: true
            Text { Layout.fillWidth: true; text: dialog.standalone ? qsTr("Import Vox voice") : qsTr("Vox dubbing"); font.pixelSize: 21; font.weight: Font.DemiBold; color: Theme.textPrimary }
            EchoButton { text: qsTr("Close"); ghost: true; enabled: !dialog.renderingGuideFor; onClicked: dialog.close() }
        }
        RowLayout {
            visible: !dialog.standalone; Layout.fillWidth: true; enabled: !dialog.renderingGuideFor
            EchoButton { text: qsTr("New request"); ghost: true; selected: dialog.page===0; onClicked: {dialog.page=0;dialog.clearReview();dialog.errorText="";} }
            EchoButton { text: qsTr("Requests (%1)").arg(dialog.tasks.length); ghost: true; selected: dialog.page===1; onClicked: {dialog.page=1;dialog.clearReview();dialog.refreshTasks(true);} }
            Item {Layout.fillWidth:true}
        }
        Flickable {
            Layout.fillWidth: true; Layout.fillHeight: true
            clip: true; contentWidth: width; contentHeight: form.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}
            ColumnLayout {
                id: form
                width: parent.width; spacing: 12
                ColumnLayout {
                    visible: dialog.page===0 && dialog.workspace.hasDocument
                    Layout.fillWidth: true; spacing: 8
                    Text {text:qsTr("Placement");color:Theme.textPrimary;font.weight:Font.DemiBold}
                    EchoComboBox {id:modePicker;objectName:"voxDubbingMode";Layout.fillWidth:true;textRole:"label";model:dialog.modes;Accessible.name:qsTr("Dubbing mode")}
                    Text {Layout.fillWidth:true;text:dialog.modes[Math.max(0,modePicker.currentIndex)].description;wrapMode:Text.WordWrap;color:Theme.textSecondary}
                    EchoComboBox {id:trackPicker;objectName:"voxDubbingTrack";Layout.fillWidth:true;model:dialog.workspace.tracks.map(t=>t.name);Accessible.name:qsTr("Target track")}
                    RowLayout {
                        Layout.fillWidth:true
                        ColumnLayout {
                            Layout.fillWidth:true
                            Text {text:dialog.actionMode==="insert"?qsTr("Insertion time"):qsTr("Start");color:Theme.textSecondary}
                            EchoTextField {id:startInput;objectName:"voxDubbingStart";Layout.fillWidth:true;font.family:"Menlo";Accessible.name:qsTr("Start time")}
                        }
                        ColumnLayout {
                            visible:dialog.actionMode!=="insert";Layout.fillWidth:true
                            Text {text:qsTr("End");color:Theme.textSecondary}
                            EchoTextField {id:endInput;objectName:"voxDubbingEnd";Layout.fillWidth:true;font.family:"Menlo";Accessible.name:qsTr("End time")}
                        }
                    }
                    EchoCheckBox {id:selectedOnly;visible:dialog.actionMode==="replace" && !!dialog.trackClip;text:qsTr("Replace only the selected clip")}
                    Text {Layout.fillWidth:true;visible:!dialog.rangeValid;text:qsTr("Choose a valid range within the project and an available track.");wrapMode:Text.WordWrap;color:Theme.warningText;font.pixelSize:Theme.fontMeta}
                }
                ColumnLayout {
                    visible:!dialog.standalone && dialog.page===0;Layout.fillWidth:true;spacing:8
                    Text {text:qsTr("Voice text (optional)");color:Theme.textSecondary}
                    TextArea {id:voiceText;objectName:"voxDubbingText";Layout.fillWidth:true;Layout.preferredHeight:84;wrapMode:TextEdit.Wrap;color:Theme.textPrimary;selectByMouse:true;placeholderText:qsTr("Enter the words to speak")}
                    Text {text:qsTr("Context for Vox (optional)");color:Theme.textSecondary}
                    TextArea {id:contextText;Layout.fillWidth:true;Layout.preferredHeight:64;wrapMode:TextEdit.Wrap;color:Theme.textPrimary;selectByMouse:true;placeholderText:qsTr("Notes for the voice performer or AI")}
                    Text {Layout.fillWidth:true;text:qsTr("Vox receives these texts and the timeline target.");wrapMode:Text.WordWrap;color:Theme.textMuted;font.pixelSize:Theme.fontMeta}
                    EchoCheckBox {id:attachGuide; visible:dialog.actionMode!=="insert"; text:qsTr("Include a local timing mix")}
                    EchoButton {objectName:"voxDubbingCreate";Layout.alignment:Qt.AlignRight;text:qsTr("Create request and open Vox");enabled:dialog.rangeValid&&!dialog.shell.processing;onClicked:dialog.createRequestForCurrent(dialog.placement(),voiceText.text,contextText.text,true,attachGuide.visible && attachGuide.checked)}
                }
                ColumnLayout {
                    visible:!dialog.standalone && dialog.page===1;Layout.fillWidth:true;spacing:8;enabled:!dialog.renderingGuideFor
                    Text {visible:!dialog.tasks.length;Layout.fillWidth:true;text:qsTr("No dubbing requests in this project yet.");color:Theme.textMuted}
                    ListView {
                        id:taskList; visible:dialog.tasks.length>0; Layout.fillWidth:true;Layout.preferredHeight:Math.min(180,dialog.tasks.length*52);clip:true;model:dialog.tasks
                        delegate: AbstractButton {
                            required property var modelData
                            width:taskList.width;height:52
                            onClicked:{dialog.taskId=modelData.request.request_id;dialog.clearReview();dialog.errorText="";}
                            background:Rectangle {radius:6;color:dialog.taskId===modelData.request.request_id?Theme.accentSurfaceQuiet:Theme.control;border.color:dialog.taskId===modelData.request.request_id?Theme.accent:Theme.border}
                            contentItem: Column {
                                anchors.fill:parent;anchors.margins:8;spacing:4
                                Text {width:parent.width;text:dialog.taskLabel(modelData);color:Theme.textPrimary;elide:Text.ElideRight}
                                Text {width:parent.width;text:modelData.request.text||"";color:Theme.textMuted;elide:Text.ElideRight;font.pixelSize:Theme.fontMeta;textFormat:Text.PlainText}
                            }
                        }
                    }
                    RowLayout {
                        Layout.fillWidth:true
                        EchoButton {text:qsTr("Check return");ghost:true;onClicked:dialog.refreshTasks(true)}
                        EchoButton {text:qsTr("Open Vox");ghost:true;enabled:!!dialog.selectedTask && dialog.selectedTask.status==="waiting";onClicked:dialog.launchSelected()}
                        EchoButton {text:qsTr("Review voice");enabled:!!dialog.selectedTask && dialog.selectedTask.status==="returned";onClicked:dialog.reviewRequest(dialog.taskId)}
                        Item {Layout.fillWidth:true}
                        EchoButton {text:qsTr("Cancel request");ghost:true;enabled:!!dialog.selectedTask && ["waiting","returned","stale","unavailable"].includes(dialog.selectedTask.status);onClicked:dialog.cancelSelected()}
                    }
                    Text {Layout.fillWidth:true;visible:!!dialog.selectedTask && dialog.selectedTask.status==="stale";text:qsTr("The project has changed. Create a new request from the current timeline.");wrapMode:Text.WordWrap;color:Theme.warningText}
                }
                ColumnLayout {
                    visible:!!dialog.reviewed;Layout.fillWidth:true;spacing:8
                    Rectangle {Layout.fillWidth:true;implicitHeight:1;color:Theme.border}
                    Text {text:qsTr("Returned voice");font.weight:Font.DemiBold;color:Theme.textPrimary}
                    Text {Layout.fillWidth:true;text:dialog.reviewed?qsTr("%1 ms · %2 Hz · %3 channels · AI-generated").arg(dialog.reviewed.manifest.duration_ms).arg(dialog.reviewed.manifest.sample_rate_hz).arg(dialog.reviewed.manifest.channels):"";wrapMode:Text.WordWrap;color:Theme.textSecondary}
                    Text {Layout.fillWidth:true;text:dialog.reviewed?dialog.reviewed.manifest.text:"";wrapMode:Text.WordWrap;color:Theme.textPrimary;textFormat:Text.PlainText}
                    Text {Layout.fillWidth:true;visible:!!dialog.reviewed && !dialog.standalone;text:dialog.reviewed && dialog.reviewed.request?dialog.modeLabel(dialog.reviewed.request.mode)+" · "+Timecode.format(dialog.reviewed.request.target.start_ms)+" – "+Timecode.format(dialog.reviewed.request.target.end_ms):"";color:Theme.textSecondary}
                    RowLayout {
                        Layout.fillWidth:true
                        EchoButton {text:preview.playbackState===MediaPlayer.PlayingState?qsTr("Pause preview"):qsTr("Listen");ghost:true;onClicked:{dialog.stopMix();if(preview.playbackState===MediaPlayer.PlayingState)preview.pause();else preview.play()}}
                        ProgressBar {Layout.fillWidth:true;from:0;to:Math.max(1,preview.duration);value:preview.position}
                        EchoButton {objectName:"voxDubbingApply";text:qsTr("Apply voice");enabled:dialog.canApply;onClicked:dialog.applyReviewed()}
                    }
                    RowLayout {
                        visible: !!dialog.reviewed && !!dialog.reviewed.mix
                        EchoButton {text:qsTr("A · Current mix");ghost:true;selected:dialog.playingMix==="original";onClicked:dialog.auditionMix("original")}
                        EchoButton {text:qsTr("B · Mix with voice");ghost:true;selected:dialog.playingMix==="candidate";onClicked:dialog.auditionMix("candidate")}
                        Text {visible:mixAudition.windowStart>=0;text:Timecode.format(dialog.auditionMillis);color:Theme.textSecondary}
                        ProgressBar {Layout.fillWidth:true;visible:mixAudition.preparing;value:waveProposalMix.progress}
                    }
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            visible: !!dialog.renderingGuideFor
            ProgressBar {
                Layout.fillWidth: true
                value: waveCollaborationGuide.progress
                Accessible.name: qsTr("Preparing the timing mix")
            }
            EchoButton {
                text: qsTr("Stop timing mix"); ghost: true
                onClicked: dialog.cancelTimingMix()
            }
        }
        Text {Layout.fillWidth:true;visible:!!dialog.errorText;text:dialog.errorText;wrapMode:Text.WordWrap;color:Theme.warningText;font.pixelSize:Theme.fontMeta;textFormat:Text.PlainText}
        Text {Layout.fillWidth:true;visible:!dialog.errorText&&!!dialog.notice;text:dialog.notice;wrapMode:Text.WordWrap;color:Theme.textMuted;font.pixelSize:Theme.fontMeta}
    }
}
