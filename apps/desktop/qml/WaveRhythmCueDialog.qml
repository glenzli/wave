import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import "Timecode.js" as Timecode

Popup {
    id: dialog
    objectName: "waveRhythmCueDialog"
    required property var shell
    required property var workspace
    property int page: 0
    property string requestId: ""
    property string renderingFor: ""
    readonly property string pendingRole: mixAudition.pendingRole
    readonly property string playingRole: mixAudition.playingRole
    readonly property int auditionMillis: mixAudition.timelineMillis
    property string notice: ""
    property var tasks: []
    property var review: null
    property alias includeTimingMix: attachGuide.checked
    property var selection: null
    readonly property bool reviewing: rhythmCue.transfer === "review"
    readonly property bool applying: rhythmCue.transfer === "apply"
    readonly property bool transferring: reviewing || applying
    readonly property var selected: tasks.find(task => task.request.request_id === requestId) || null
    readonly property bool canReviewReturn: !transferring && !!selected && selected.status === "return_available"
    readonly property bool superseded: !!review && !!selection && !!selection.request_id
        && (!selected || selected.request.request_id !== selection.request_id
            || selected.status !== "return_available" || selected.latest_hash !== review.manifest_hash)
    readonly property var startValue: Timecode.parse(startInput.text)
    readonly property var endValue: Timecode.parse(endInput.text)
    readonly property bool rangeValid: startValue !== null && endValue !== null
        && endValue > startValue && endValue <= workspace.durationMillis
    readonly property bool guideAvailable: rangeValid && endValue - startValue <= 20 * 60 * 1000

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(720, parent.width - 32)
    height: Math.min(580, parent.height - 32)
    padding: Theme.spaceLg
    modal: true
    focus: true
    closePolicy: renderingFor || applying ? Popup.NoAutoClose : Popup.CloseOnEscape
    background: Rectangle { color: Theme.panelRaised; border.color: Theme.border; radius: Theme.dialogRadius }
    onClosed: clearReview()

    function project() {
        return {project_id: workspace.document.id, revision_id: Number(workspace.document.revisionId)};
    }
    function call(operation, spec) {
        const result = rhythmCue.command(operation, Object.assign(project(), spec || {}));
        if (result.error) notice = result.error;
        return result;
    }
    function refresh() {
        const result = call("list");
        if (result.error) return;
        tasks = result.tasks;
        if (!selected) requestId = tasks.length ? tasks[0].request.request_id : "";
    }
    function taskStatus(task) {
        if (!task) return "";
        switch (task.status) {
        case "draft": return qsTr("Request is ready to send.");
        case "waiting": return qsTr("Waiting for Rhythm to return stems.");
        case "return_available": return qsTr("A version is ready to review.");
        case "applied": return qsTr("This version has already been adopted.");
        case "stale": return qsTr("Audio placement changed in the cue range. Create a cue from the current timeline.");
        case "return_unavailable": return qsTr("Wave could not read the returned version. Check the export in Rhythm.");
        default: return qsTr("The Rhythm task folder is unavailable.");
        }
    }
    function present(brief, scope, range): bool {
        if (!workspace.hasDocument || !shell.flushDrafts() || workspace.revisionConflict) return false;
        workspace.stopPlayback();
        materialPlayer.stop();
        clearReview();
        notice = "";
        const targeted = scope === "selection" ? range : scope === "project" ? null
            : workspace.editingRange ? {startMs: workspace.editingRange.start, endMs: workspace.editingRange.end} : null;
        startInput.text = Timecode.format(targeted ? targeted.startMs : 0);
        endInput.text = Timecode.format(targeted ? targeted.endMs : workspace.durationMillis);
        titleInput.text = workspace.document.name;
        briefInput.text = brief || "";
        attachGuide.checked = false;
        refresh();
        page = brief || !tasks.length ? 0 : 1;
        open();
        return true;
    }
    function createRequest() {
        if (!rangeValid || !shell.flushDrafts()) return null;
        notice = "";
        const result = call("create", {title: titleInput.text, brief: briefInput.text,
            start_ms: startValue, end_ms: endValue});
        if (result.error) return result;
        requestId = result.request.request_id;
        shell.projectDirty = true;
        refresh();
        page = 1;
        if (attachGuide.checked && guideAvailable) {
            renderingFor = requestId;
            waveCollaborationGuide.renderReference(workspace.document, result.reference_url,
                result.request.start_ms, result.request.end_ms);
        } else {
            publish(requestId, false);
        }
        return result;
    }
    function publish(id, includeReference) {
        const result = call("publish", {request_id: id, include_reference: includeReference});
        refresh();
        if (!result.error) openRhythm(id);
    }
    function openRhythm(id) {
        notice = "";
        const result = call("launch", {request_id: id});
        if (result.launched) notice = qsTr("Rhythm is open. Return here to review its stems.");
    }
    function stopAudition() { mixAudition.stop(); }
    function cancelTimingMix() {
        if (!renderingFor) return;
        renderingFor = "";
        waveCollaborationGuide.cancel();
        notice = qsTr("Timing mix cancelled. You can still send the request.");
    }
    function clearReview() {
        stopAudition();
        review = null;
        selection = null;
        rhythmCue.clearReview();
    }
    function reviewTake(id, path, start) {
        if (transferring || !shell.flushDrafts()) return false;
        clearReview();
        notice = "";
        if (id) requestId = id;
        const spec = Object.assign(project(), {request_id: id || null,
            standalone_path: path || null, start_ms: start === undefined ? null : start});
        const result = rhythmCue.startTransfer("review", spec);
        if (result.error) {
            notice = result.error;
            return false;
        }
        selection = spec;
        return true;
    }
    function audition(role) {
        if (!review || transferring) return;
        const revision = workspace.document;
        if (!selection || Number(revision.revisionId) !== selection.revision_id) {
            notice = qsTr("The timeline changed. Review the take again.");
            return;
        }
        const replacements = new Set(review.sources.map(source => source.clipId));
        const draft = Object.assign({}, revision, review.document, {
            clipSources: revision.clipSources.filter(source => !replacements.has(source.clipId))
                .concat(review.sources)
        });
        const originalEnd = Math.min(review.end_ms, workspace.durationMillis);
        if (role === "original" && originalEnd <= review.start_ms) {
            notice = qsTr("The existing mix ends before this cue.");
            return;
        }
        notice = "";
        mixAudition.play(role, revision, draft, review.start_ms, originalEnd, review.end_ms, workspace.playheadMillis);
    }
    function adopt() {
        if (!review || !selection || transferring || superseded || !shell.flushDrafts() || workspace.revisionConflict) return false;
        stopAudition();
        notice = "";
        if (Number(workspace.document.revisionId) !== selection.revision_id) {
            notice = qsTr("The timeline changed. Review the take again.");
            return false;
        }
        const result = rhythmCue.startTransfer("apply", {selection: selection, manifest_hash: review.manifest_hash});
        if (result.error) {
            notice = result.error;
            return false;
        }
        return true;
    }
    function finishAdoption(result) {
        const revision = JSON.parse(result.revision_json);
        shell.projectDirty = true;
        backend.refresh();
        if (!revision || revision.error) {
            notice = qsTr("The stems were saved. Reopen the project to see the updated timeline.");
            return;
        }
        if (Number(revision.revisionId) !== selection.revision_id)
            workspace.publishSavedRevision(revision);
        workspace.refreshAssemblyList();
        workspace.seekTo(review.start_ms);
        close();
    }

    Connections {
        target: rhythmCue
        function onTransferFinished(operation, result) {
            if (!dialog.selection) return;
            if (result.error) {
                dialog.notice = result.error;
                if (operation === "review") dialog.selection = null;
                return;
            }
            if (operation === "apply") {
                dialog.finishAdoption(result);
                return;
            }
            if (result.cancelled) {
                dialog.selection = null;
                dialog.notice = qsTr("Stem review cancelled.");
                return;
            }
            dialog.review = result;
            if (dialog.selection.request_id) dialog.refresh();
        }
    }
    WaveHandoffMixAudition {
        id: mixAudition
        renderer: waveProposalMix
        transport: materialPlayer
        onFailed: message => dialog.notice = message
    }
    Connections {
        target: dialog.shell
        function onActiveChanged() {
            if (dialog.opened && dialog.shell.active && dialog.page === 1
                && !dialog.renderingFor && !dialog.transferring)
                dialog.refresh();
        }
    }
    Connections {
        target: waveCollaborationGuide
        function onStateChanged() {
            if (!dialog.renderingFor || waveCollaborationGuide.running) return;
            const id = dialog.renderingFor;
            dialog.renderingFor = "";
            if (waveCollaborationGuide.hasResult) {
                dialog.publish(id, true);
            } else {
                dialog.notice = waveCollaborationGuide.errorText || qsTr("The reference mix was not saved.");
            }
        }
    }
    FileDialog {
        id: browse
        title: qsTr("Open Rhythm stem manifest")
        nameFilters: [qsTr("Rhythm stem manifest (rhythm-audio.json)")]
        onAccepted: {
            dialog.page = 1;
            dialog.reviewTake("", rhythmCue.localPath(selectedFile), Math.round(dialog.workspace.playheadMillis));
        }
    }

    contentItem: ColumnLayout {
        spacing: Theme.spaceMd
        RowLayout {
            Text { Layout.fillWidth: true; text: qsTr("Rhythm cues"); color: Theme.textPrimary; font.pixelSize: 22 }
            EchoButton { text: qsTr("Import stems…"); ghost: true; enabled: !dialog.renderingFor && !dialog.transferring; onClicked: browse.open() }
            EchoButton { text: qsTr("Close"); ghost: true; enabled: !dialog.renderingFor && !dialog.applying; onClicked: dialog.close() }
        }
        RowLayout {
            enabled: !dialog.renderingFor && !dialog.transferring
            EchoButton {
                text: qsTr("New cue"); selected: dialog.page === 0; ghost: true
                onClicked: { dialog.clearReview(); dialog.page = 0; dialog.notice = ""; }
            }
            EchoButton {
                text: qsTr("Requests (%1)").arg(dialog.tasks.length); selected: dialog.page === 1; ghost: true
                onClicked: { dialog.page = 1; dialog.notice = ""; dialog.refresh(); }
            }
        }
        ScrollView {
            Layout.fillWidth: true; Layout.fillHeight: true
            contentWidth: availableWidth
            ColumnLayout {
                width: parent.width
                spacing: Theme.spaceMd
                ColumnLayout {
                    visible: dialog.page === 0
                    Layout.fillWidth: true
                    Label { text: qsTr("Cue title"); color: Theme.textSecondary }
                    TextField { id: titleInput; Layout.fillWidth: true; maximumLength: 256 }
                    Label { text: qsTr("Music brief"); color: Theme.textSecondary }
                    TextArea {
                        id: briefInput; objectName: "rhythmCueBrief"; Layout.fillWidth: true; Layout.preferredHeight: 104
                        wrapMode: TextEdit.Wrap; selectByMouse: true
                        placeholderText: qsTr("Describe the cue, its mood, and any timing changes.")
                    }
                    RowLayout {
                        Label { text: qsTr("Start"); color: Theme.textSecondary }
                        TextField { id: startInput; Layout.fillWidth: true; Accessible.name: qsTr("Start time") }
                        Label { text: qsTr("End"); color: Theme.textSecondary }
                        TextField { id: endInput; Layout.fillWidth: true; Accessible.name: qsTr("End time") }
                    }
                    EchoCheckBox {
                        id: attachGuide; objectName: "rhythmCueAttachGuide"
                        text: qsTr("Include a local timing mix")
                        enabled: dialog.guideAvailable
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: dialog.rangeValid && !dialog.guideAvailable
                        text: qsTr("Choose a range of up to 20 minutes to include a Rhythm timing mix.")
                        color: Theme.textSecondary; wrapMode: Text.WordWrap
                    }
                    EchoButton {
                        objectName: "rhythmCueCreate"
                        text: qsTr("Create cue and open Rhythm")
                        enabled: dialog.rangeValid && titleInput.text.trim().length > 0
                            && briefInput.text.trim().length > 0 && briefInput.text.length <= 4000
                        onClicked: dialog.createRequest()
                    }
                }
                ColumnLayout {
                    visible: dialog.page === 1 && dialog.tasks.length > 0
                    Layout.fillWidth: true
                    enabled: !dialog.renderingFor && !dialog.transferring
                    EchoComboBox {
                        id: requestPicker
                        Layout.fillWidth: true
                        model: dialog.tasks.map(task => task.request.title + " · " + Timecode.format(task.request.start_ms))
                        currentIndex: dialog.tasks.findIndex(task => task.request.request_id === dialog.requestId)
                        onActivated: index => {
                            dialog.requestId = dialog.tasks[index].request.request_id;
                            dialog.clearReview();
                            dialog.notice = "";
                        }
                    }
                    RowLayout {
                        EchoButton { text: qsTr("Check return"); ghost: true; onClicked: { dialog.notice = ""; dialog.refresh(); } }
                        EchoButton {
                            text: dialog.selected && dialog.selected.status === "draft" ? qsTr("Open without timing mix") : qsTr("Open Rhythm")
                            ghost: true; enabled: !!dialog.selected && dialog.selected.can_open
                            onClicked: {
                                if (dialog.selected.status === "draft") dialog.publish(dialog.requestId, false);
                                else dialog.openRhythm(dialog.requestId);
                            }
                        }
                        EchoButton {
                            objectName: "rhythmCueReview"
                            text: qsTr("Review returned stems")
                            enabled: dialog.canReviewReturn
                            onClicked: dialog.reviewTake(dialog.requestId, "", undefined)
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: !!dialog.selected && !dialog.renderingFor
                        text: dialog.taskStatus(dialog.selected)
                        wrapMode: Text.WordWrap
                        Accessible.role: Accessible.StaticText
                        color: Theme.textSecondary
                    }
                }
                ColumnLayout {
                    visible: !!dialog.review
                    enabled: !dialog.transferring
                    Layout.fillWidth: true
                    Label {
                        Layout.fillWidth: true
                        text: dialog.review ? dialog.review.manifest.title + " · "
                            + Timecode.format(dialog.review.start_ms) + " – " + Timecode.format(dialog.review.end_ms) : ""
                        color: Theme.textPrimary; elide: Text.ElideRight; textFormat: Text.PlainText
                    }
                    Text {
                        Layout.fillWidth: true
                        text: dialog.review ? dialog.review.manifest.tracks.map(track => track.name).join(" · ") : ""
                        color: Theme.textSecondary; wrapMode: Text.Wrap; textFormat: Text.PlainText
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: !!dialog.review && !!dialog.selection && !!dialog.selection.request_id
                            && !!dialog.selected && dialog.selected.mix_changed
                        text: qsTr("You are auditioning this cue with the current Wave mix.")
                        color: Theme.textSecondary; wrapMode: Text.WordWrap
                    }
                    RowLayout {
                        EchoButton {
                            objectName: "rhythmCueAuditionA"
                            text: qsTr("A · Current mix"); ghost: true; selected: dialog.playingRole === "original"
                            onClicked: dialog.audition("original")
                        }
                        Text {
                            visible: mixAudition.windowStart >= 0
                            text: Timecode.format(dialog.auditionMillis)
                            color: Theme.textSecondary
                        }
                        EchoButton {
                            objectName: "rhythmCueAuditionB"
                            text: qsTr("B · Mix with cue"); ghost: true; selected: dialog.playingRole === "candidate"
                            onClicked: dialog.audition("candidate")
                        }
                        EchoButton {
                            objectName: "rhythmCueAdopt"
                            text: dialog.review && dialog.review.replaces_cue ? qsTr("Adopt new cue version") : qsTr("Add stems to mix")
                            enabled: !dialog.pendingRole && !dialog.superseded
                            onClicked: dialog.adopt()
                        }
                    }
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            visible: dialog.transferring
            ColumnLayout {
                Layout.fillWidth: true
                Label {
                    text: dialog.reviewing ? qsTr("Checking Rhythm stems…") : qsTr("Saving accepted stems…")
                    color: Theme.textSecondary
                }
                ProgressBar { Layout.fillWidth: true; indeterminate: dialog.transferring }
            }
            EchoButton {
                visible: dialog.reviewing
                text: qsTr("Cancel review")
                ghost: true
                onClicked: rhythmCue.cancelReview()
            }
        }
        RowLayout {
            Layout.fillWidth: true
            visible: !!dialog.renderingFor || mixAudition.preparing
            ProgressBar {
                Layout.fillWidth: true
                value: dialog.renderingFor ? waveCollaborationGuide.progress : waveProposalMix.progress
                Accessible.name: qsTr("Preparing audio")
            }
            EchoButton {
                visible: !!dialog.renderingFor
                text: qsTr("Stop timing mix")
                ghost: true
                onClicked: dialog.cancelTimingMix()
            }
        }
        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: dialog.superseded ? qsTr("The returned take changed or is unavailable. Review it again before adopting.")
                : dialog.notice
            color: Theme.textSecondary; textFormat: Text.PlainText; wrapMode: Text.WordWrap
        }
    }
}
