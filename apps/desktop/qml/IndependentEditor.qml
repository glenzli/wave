//! A document-oriented shell over the shared single-source and multitrack editors.
//! It never constructs Library browsing, scanning, or automatic analysis surfaces.
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import EchoDesktop
import "WaveAssistantEdits.js" as AssistantEdits

ApplicationWindow {
    id: window
    width: 1500; height: 900
    minimumWidth: 1240; minimumHeight: 720
    visible: true
    color: Theme.window
    title: (independentEditor.projectPath ? independentEditor.projectPath.split("/").pop() : qsTr("Untitled project")) + (projectDirty ? " *" : "") + " — " + qsTr("Wave · Audio editing")
    flags: Qt.Window | Qt.ExpandedClientAreaHint | Qt.NoTitleBarBackgroundHint
    palette.window: Theme.window
    palette.windowText: Theme.textPrimary
    palette.text: Theme.textPrimary
    palette.base: Theme.control
    palette.button: Theme.buttonSurface
    palette.buttonText: Theme.textPrimary
    palette.highlight: Theme.accent
    palette.highlightedText: Theme.accentText
    readonly property bool mixerValidation: waveAssistantTestCase === "mixer-workflow"
    readonly property string independentSmokeReport: mixerValidation ? mixerSmoke.reportJson : waveAudioEditValidation ? audioEditSmoke.reportJson : waveAssistantValidation ? assistantSmoke.reportJson : waveVoxValidationPhase ? voxSmoke.reportJson : independentHandoffValidation ? handoffSmoke.reportJson : independentDisclosureValidation ? disclosureSmoke.reportJson : independentClickValidation ? clickSmoke.reportJson : independentAiValidation ? aiSmoke.reportJson : smoke.reportJson
    readonly property int independentSmokeStage: mixerValidation ? mixerSmoke.stage : waveAudioEditValidation ? audioEditSmoke.stage : waveAssistantValidation ? assistantSmoke.stage : waveVoxValidationPhase ? voxSmoke.stage : independentHandoffValidation ? handoffSmoke.stage : independentDisclosureValidation ? disclosureSmoke.stage : independentClickValidation ? clickSmoke.stage : independentAiValidation ? aiSmoke.stage : smoke.stage
    AssemblyMixerSmoke {
        id: mixerSmoke
        shell: window
        assembly: assembly
        fixtureRoot: window.mixerValidation ? independentSmokeRoot : ""
        reopening: independentSmokeReopen
    }
    IndependentEditorSmoke { id: smoke; shell: window; editor: editor; assembly: assembly; fixtureRoot: window.mixerValidation || waveAudioEditValidation || waveAssistantValidation || waveVoxValidationPhase || independentHandoffValidation || independentDisclosureValidation || independentAiValidation || independentClickValidation ? "" : independentSmokeRoot; reopening: independentSmokeReopen }
    IndependentAudioEditSmoke { id:audioEditSmoke; shell:window;editor:editor;assembly:assembly;repairDialog:audioEditDialog;fixtureRoot:waveAudioEditValidation?independentSmokeRoot:"";kind:waveAudioEditValidation;reopening:independentSmokeReopen }
    IndependentAssistantSmoke { id: assistantSmoke; shell:window; editor:editor; assembly:assembly; generationMenu:emptyGenerationMenu; testCase:waveAssistantTestCase; fixtureRoot:waveAssistantValidation?independentSmokeRoot:""; provider:waveAssistantValidation; requestedModel:waveAssistantTestModel; requestedEffort:waveAssistantTestEffort; reopening:independentSmokeReopen }
    IndependentAiSmoke { id: aiSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentAiValidation && !independentClickValidation && !independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    IndependentHandoffSmoke { id: handoffSmoke; shell: window; editor: editor; fixtureRoot: independentHandoffValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    IndependentVoxDubbingSmoke {id:voxSmoke;shell:window;assembly:assembly;dubbing:dubbingDialog;fixtureRoot:independentSmokeRoot;mode:waveVoxValidationMode;phase:waveVoxValidationPhase}
    VoxDubbingDialog { id: dubbingDialog; workspace: assembly; shell: window }
    function openAudioRepair(kind: string): bool {
        if (audioEditDialog.present(kind)) { notice=""; return true; }
        notice=qsTr("Select one audio source or a single timeline clip first.");
        return false;
    }
    function openVoxResult(result: url): void {
        if (processing || !flushDrafts()) return;
        if (assets.length && !assembly.hasDocument) showMultitrack();
        else if (assembly.hasDocument) multitrack=true;
        if (assets.length && !assembly.hasDocument) {
            notice=qsTr("Open a multitrack project before importing a voice."); return;
        }
        dubbingDialog.presentStandalone(result);
    }
    property var assets: []
    property var selectedAsset: null
    property var clipAsset: null
    property string clipId: ""
    property bool multitrack: false
    property bool assistantVisible: false
    property bool projectDirty: false
    readonly property bool hasProject: !!independentEditor.projectPath || assets.length > 0 || assembly.hasDocument || projectDirty
    readonly property bool draftsRecoverable: !draftConflict && !editor.dirty && !assembly.dirty
    readonly property bool draftConflict: editor.projectRevisionConflict || editor.sourceRevisionConflict || assembly.revisionConflict
    readonly property string recoveryStatusText: draftConflict
        ? qsTr("Conflicting edits are only in this window. Keep it open until you resolve the conflict.")
        : !draftsRecoverable ? qsTr("Your latest edits have not been saved yet.")
                             : qsTr("Changes are recoverable. Save the project to keep a portable copy.")
    property bool ready: false
    property bool allowClose: false
    property bool closeAfterSave: false
    property bool returnHomeOnClose: false
    property string notice: ""
    GeneratedMaterialMenu {
        id: emptyGenerationMenu
        assemblyId: window.multitrack && assembly.hasDocument ? assembly.document.id : ""
        onMaterialAccepted: assetId => {
            window.refreshSources();
            if (window.multitrack) assembly.revealMaterial(assetId);
            else if (!window.clipId) window.selectedAsset=window.assets.find(asset=>asset.id===assetId)||window.selectedAsset;
        }
    }
    EchoSettingsDialog { id: settingsDialog }
    function openSettings(): void { settingsDialog.open(); }
    SourceDisclosureSmoke { id: disclosureSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    ClickRepairSmoke { id: clickSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentClickValidation && !independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    readonly property bool processing: externalReview.visible || waveExternalAudioEdit.running || waveExternalAudioEdit.accepting || waveAudioEdit.running || waveAudioEdit.accepting || waveRecording.recording || waveRecording.requesting || waveAssistant.busy || generatedNarration.accepting || generatedSoundMaterial.accepting || clickAnalysis.running || selectionTranscription.running || independentEditor.busy || renderExporter.running || renderedSpectralWorkingCopy.running || soundAssemblyController.running || noiseProfile.running

    function assistantContext(scope: string, includeTranscript: bool): var {
        return AssistantEdits.context(window,editor,assembly,scope,includeTranscript,value=>waveAssistant.fingerprint(value));
    }
    function applyAssistantProposal(id: string, proposal: var): bool {
        if (processing || !proposal) return false;
        const pending=waveAssistant.exchanges.find(e=>e.id===id&&e.status==="completed"&&!e.resolution&&e.proposal);
        if (!pending || JSON.stringify(pending.proposal)!==JSON.stringify(proposal)) return false;
        const current=assistantContext(proposal.scope,false);
        if (!current || current.base!==proposal.base || current.mode!==proposal.mode || draftConflict || !waveAssistant.validate(id,current)) return false;
        if (proposal.timeline_plan) {
            const context = window.externalMcpContext;
            if (!context || !context.selection)
                return false;
            return externalReview.present({
                job_id: id, assistant_id: id, project_id: context.project_id,
                revision_id: context.revision_id, clip_id: context.selection.clip_id,
                plan: proposal.timeline_plan
            });
        }
        const multitrackEdit=proposal.mode==="multitrack";
        if (["neural_denoise","speech_restore","separate_vocals"].includes(proposal.action) &&
            ((current.mode==="multitrack"&&assembly.selectionCount!==1)||window.clipId))return false;
        if (proposal.action==="transcribe" && !editor.transcriptPanel.transcriptionRangeValid) return false;
        if (proposal.action==="export" && window.clipId) return false;
        if (proposal.action==="generate_narration" && generatedNarration.running) return false;
        if ((proposal.action==="generate_sound" || proposal.action==="generate_music") && generatedSoundMaterial.running) return false;
        const before=multitrackEdit?assembly.authoredJson(assembly.document):JSON.stringify(editor.adjustment.snapshot());
        const saved=multitrackEdit?AssistantEdits.applyAssembly(assembly,proposal.edits):AssistantEdits.applySource(editor,proposal.edits);
        if (!saved) return false;
        if (!waveAssistant.resolve(id,"applied")) {
            const after=multitrackEdit?assembly.authoredJson(assembly.document):JSON.stringify(editor.adjustment.snapshot());
            if (before!==after) {
                if(multitrackEdit) assembly.undo(); else editor.undo();
            }
            return false;
        }
        if (proposal.action==="transcribe") { editor.transcriptFocus=true; editor.transcriptPanel.requestTranscription(); }
        else if (proposal.action==="noise_profile" && current.selection) { editor.spectralFocus=true; editor.captureNoise(current.selection.startMs,current.selection.endMs); }
        else if (proposal.action==="vox_dubbing") dubbingDialog.present(proposal.action_text);
        else if (proposal.action==="analyze_output") editor.debugAnalyzeOutput();
        else if (["neural_denoise","speech_restore","separate_vocals"].includes(proposal.action))
            openAudioRepair(proposal.action==="neural_denoise"?"denoise":proposal.action==="speech_restore"?"restore":"separate_vocals");
        else if (["generate_narration","generate_sound","generate_music"].includes(proposal.action))
            emptyGenerationMenu.presentProposal(proposal.action,proposal.action_text,proposal.duration_seconds);
        else if (proposal.action==="export") exportAudio();
        return true;
    }
    Connections { target: waveAssistant; function onProjectChanged(){if(window.ready)window.projectDirty=true;} }

    readonly property var externalMcpContext: {
        if (!window.ready || !window.multitrack || !assembly.hasDocument)
            return null;
        const clip = assembly.selectionCount === 1 ? assembly.selectedClip : null;
        const location = clip ? assembly.clipLocation(clip.id) : null;
        const track = location ? assembly.tracks[location.trackIndex] : null;
        let selection = null;
        if (track) {
            const end = clip.timelineStartMillis + clip.sourceEndMillis - clip.sourceStartMillis;
            const marker = assembly.markers.find(item => item.id === assembly.selectedMarkerId && item.endMillis > item.startMillis);
            if (!marker || (marker.startMillis >= clip.timelineStartMillis && marker.endMillis <= end)) {
                selection = { clip_id: clip.id, track_id: track.id, asset_id: clip.assetId,
                    start_ms: marker ? marker.startMillis : clip.timelineStartMillis,
                    end_ms: marker ? marker.endMillis : end };
            }
        }
        return { project_id: assembly.document.id, revision_id: Number(assembly.document.revisionId),
            title: assembly.document.name, selection: selection,
            duration_ms: Math.round(assembly.durationMillis),
            tracks: assembly.tracks.map(track => ({ id: track.id, name: track.name })),
            available: window.draftsRecoverable && !window.processing && !audioEditDialog.visible };
    }
    onExternalMcpContextChanged: waveExternalMcp.publishContext(externalMcpContext || ({}))
    Connections {
        target: waveExternalMcp
        function onConnectionChanged(): void { waveExternalMcp.publishContext(window.externalMcpContext || ({})); }
        function onProposalRequested(proposal: var): void {
            if (!externalReview.present(proposal))
                waveExternalMcp.report(proposal.job_id, "failed", { error: "selection_changed_or_editor_busy" });
        }
    }

    function refreshSources(): void {
        const selectedId = selectedAsset ? selectedAsset.id : "";
        assets = backend.listAssets().filter(value => !value.assemblyId);
        selectedAsset = assets.find(value => value.id === selectedId) || assets[0] || null;
    }
    function importAudioFiles(files): void {
        if (window.flushDrafts()) streamImport.present(files);
    }
    function flushDrafts(): bool {
        contentItem.forceActiveFocus();
        return checkpointDrafts();
    }
    function checkpointDrafts(): bool {
        if (editor.dirty) editor.save();
        if (editor.dirty || editor.sourceRevisionConflict) return false;
        if (assembly.dirty && !assembly.checkpointRevision()) return false;
        return true;
    }
    function chooseSource(index: int): void {
        if (!flushDrafts()) return;
        clipId = ""; clipAsset = null;
        selectedAsset = assets[index] || null;
        multitrack = false;
    }
    function showMultitrack(): void {
        if (!flushDrafts()) return;
        clipId = ""; clipAsset = null;
        if (!assembly.hasDocument && assets.length) {
            assembly.loadRevision(backend.createSoundAssembly(qsTr("Untitled project"), assets.map(value => value.id), assets.length <= assembly.trackLimit ? "layered" : "sequence"));
            projectDirty = true;
            assembly.sourcesVisible = true;
        }
        multitrack = true;
    }
    function saveProject(saveAs: bool): bool {
        if (processing || !flushDrafts()) return false;
        player.stop(); materialPlayer.stop();
        if (saveAs || !independentEditor.projectPath || !independentEditor.projectPath.toLowerCase().endsWith(".wave")) saveDialog.open();
        else independentEditor.saveProject(independentEditor.projectUrl);
        return true;
    }
    function exportAudio(): void {
        if (processing) return;
        if (multitrack) assembly.exportMix(); else editor.openExport();
    }
    function requestClose(returnHome: bool): void {
        if (allowClose || closeDialog.visible || closeAfterSave) return;
        if (audioEditDialog.visible) { notice=qsTr("Finish reviewing your audio edit before closing."); return; }
        if (recordingDialog.visible) { notice=qsTr("Finish reviewing your recording before closing."); return; }
        if (processing) { notice = qsTr("Finish or cancel the current operation before closing."); return; }
        returnHomeOnClose = returnHome;
        contentItem.forceActiveFocus();
        if (projectDirty || editor.dirty || assembly.dirty) closeDialog.open();
        else finishClose();
    }
    function finishClose(): void {
        if (returnHomeOnClose && !independentEditor.launchEditor([])) return;
        assembly.historyDialog.close();
        independentEditor.finishSession();
        allowClose = true;
        Qt.callLater(() => window.close());
    }
    Component.onCompleted: {
        settingsDialog.uiPrefs = uiPrefs;
        settingsDialog.inferencePrefs = inferencePrefs;
        Theme.mode = uiPrefs.mode;
        refreshSources();
        assembly.refreshAssemblies();
        if (assembly.hasDocument) multitrack = true;
        ready = true; projectDirty = assets.length > 0 && !independentEditor.projectPath;
    }
    onActiveChanged: if (active && ready && !assets.length) independentEditor.refreshRecentProjects()
    onClosing: close => {
        if (allowClose) return;
        close.accepted = false;
        requestClose(false);
    }
    Connections {
        target: uiPrefs
        function onModeChanged() { Theme.mode = uiPrefs.mode; }
    }
    Connections {
        target: backend
        function onAssetsChanged(): void { refreshSources(); }
        function onProjectContentChanged(): void { if (ready) projectDirty = true; }
        function onProcessingRecipesChanged(): void { if (ready) projectDirty = true; }
    }
    Connections {
        target: generatedNarration
        function onAccepted(): void { if (ready) projectDirty = true; }
    }
    Connections {
        target: generatedSoundMaterial
        function onAccepted(): void { if (ready) projectDirty = true; }
    }
    Connections {
        target: independentEditor
        function onAudioImported(ids): void {
            backend.refresh(); refreshSources();
            if (ids.length) selectedAsset = assets.find(value => value.id === ids[0]) || selectedAsset;
            if (multitrack && !assembly.hasDocument) showMultitrack();
            projectDirty = true;
        }
        function onProjectSaved(): void {
            projectDirty = false;
            if (closeAfterSave) { closeAfterSave = false; finishClose(); }
        }
        function onStateChanged(): void {
            if (closeAfterSave && !independentEditor.busy && independentEditor.errorText)
                closeAfterSave = false;
        }
    }
    Timer {
        id: recoveryTimer; interval: 1500
        onTriggered: if (!processing && !editor.adjustment.gestureActive) checkpointDrafts(); else restart();
    }
    Shortcut { sequences: [StandardKey.Save]; onActivated: saveProject(false) }
    Shortcut { sequences: [StandardKey.SaveAs]; onActivated: saveProject(true) }
    Shortcut { sequences: [StandardKey.Open]; onActivated: audioDialog.open() }
    Shortcut { sequences: [StandardKey.New]; onActivated: independentEditor.launchEditor([]) }

    menuBar: MenuBar {
        Menu {
            title: qsTr("File")
            MenuItem { text: qsTr("New editing window"); onTriggered: independentEditor.launchEditor([]) }
            MenuItem { text: qsTr("Open audio…"); enabled: !window.processing; onTriggered: audioDialog.open() }
            MenuItem { text: qsTr("Record audio…"); enabled: !window.processing; onTriggered: recordingDialog.present() }
            MenuItem { text: qsTr("Open project…"); onTriggered: projectDialog.open() }
            MenuItem { text: qsTr("Import Vox clip…"); enabled: !window.processing; onTriggered: voxResultDialog.open() }
            MenuSeparator {}
            MenuItem { text: qsTr("Save project"); enabled: !window.processing; onTriggered: window.saveProject(false) }
            MenuItem { text: qsTr("Save project as…"); enabled: !window.processing; onTriggered: window.saveProject(true) }
            MenuItem { text: qsTr("Export audio…"); enabled: window.selectedAsset !== null && !window.processing; onTriggered: window.exportAudio() }
            MenuSeparator {}
            MenuItem { text: qsTr("Close project"); enabled: window.hasProject && !window.processing; onTriggered: window.requestClose(true) }
            MenuItem { text: qsTr("Close window"); onTriggered: window.close() }
            MenuSeparator {}
            MenuItem { text: qsTr("Settings"); onTriggered: window.openSettings() }
        }
        Menu {
            title: qsTr("Edit")
            MenuItem { text: qsTr("AI audio repair…"); enabled:window.selectedAsset!==null&&!window.processing; onTriggered:window.openAudioRepair("denoise") }
            MenuItem {
                objectName: "externalCodexMenuItem"
                text: waveExternalMcp.connected ? qsTr("Disconnect external Codex") : qsTr("Connect external Codex…")
                enabled: !window.processing
                onTriggered: {
                    if (waveExternalMcp.connected) {
                        waveExternalMcp.disconnectCodex();
                        window.notice = "";
                    } else {
                        externalConnection.open();
                    }
                }
            }
            MenuSeparator {}
            MenuItem { text: qsTr("Copy clips"); enabled: window.multitrack && assembly.selectionCount > 0 && !window.processing; onTriggered: assembly.copySelectedClips() }
            MenuItem { text: qsTr("Cut clips"); enabled: window.multitrack && assembly.selectionCount > 0 && assembly.totalClipCount() > assembly.selectionCount && !window.processing; onTriggered: assembly.cutSelectedClips() }
            MenuItem { text: qsTr("Paste clips at playhead"); enabled: window.multitrack && assembly.canPasteClips && !window.processing; onTriggered: assembly.pasteClips() }
        }
    }
    header: IndependentTitleBar {
        readonly property var activeEditor: window.multitrack ? assembly : editor
        hostWindow: window
        projectName: independentEditor.projectPath ? independentEditor.projectPath.split("/").pop() : qsTr("Untitled project")
        dirty: window.projectDirty
        processing: window.processing
        hasSource: window.selectedAsset !== null
        hasProject: window.hasProject
        multitrack: window.multitrack
        canUndo: activeEditor.canUndo
        canRedo: activeEditor.canRedo
        assistantVisible: window.assistantVisible
        projectStatus: window.projectDirty ? window.recoveryStatusText : ""
        onAssistantRequested: window.assistantVisible=!window.assistantVisible
        onSettingsRequested: window.openSettings()
        onUndoRequested: activeEditor.undo()
        onRedoRequested: activeEditor.redo()
        onWaveformRequested: if (window.flushDrafts()) { window.clipId = ""; window.multitrack = false; }
        onMultitrackRequested: window.showMultitrack()
        onOpenProjectRequested: projectDialog.open()
        onCloseProjectRequested: window.requestClose(true)
        onSaveRequested: window.saveProject(false)
        onExportRequested: window.exportAudio()
    }
    ColumnLayout {
        anchors.fill: parent; spacing: 0
        RowLayout {
            Layout.fillWidth: true; Layout.fillHeight: true; spacing: 0
            StackLayout {
                Layout.fillWidth: true; Layout.fillHeight: true
                enabled: !independentEditor.busy
                currentIndex: window.assets.length === 0 ? 0 : window.multitrack ? 2 : 1
                IndependentEditorHome {
                    controller: independentEditor
                    onOpenAudioRequested: audioDialog.open()
                    onRecordRequested: recordingDialog.present()
                    onOpenProjectRequested: projectDialog.open()
                    onGenerationRequested: anchor => emptyGenerationMenu.popup(anchor, 0, anchor.height)
                }
                SoundEditingWorkspace {
                    id: editor
                    asset: window.clipId ? window.clipAsset : window.selectedAsset
                    projectClipId: window.clipId
                    projectSources: window.assets
                    waveWorkflowsAvailable: true
                    sourcePickerEnabled: !window.processing
                    inspectorSpaceAvailable: !window.assistantVisible
                    onInspectorSpaceRequested: window.assistantVisible = false
                    onProjectSourceRequested: sourceId => window.chooseSource(window.assets.findIndex(asset => asset.id === sourceId))
                    onImportSourceRequested: audioDialog.open()
                    onRecordSourceRequested: recordingDialog.present()
                    onAudioRepairRequested: window.openAudioRepair("denoise")
                    onDirtyChanged: if (dirty) { window.projectDirty = true; recoveryTimer.restart(); }
                    onReturnToProjectRequested: { if (window.flushDrafts()) { window.clipId = ""; window.multitrack = true; } }
                    onSourceRevisionReloaded: source => { window.selectedAsset = source; }
                    onProjectClipSaved: revision => assembly.acceptClipRevision(revision)
                    onProjectRevisionReloaded: revision => {
                        assembly.loadRevision(revision);
                        window.clipId = "";
                        window.clipAsset = null;
                        window.multitrack = true;
                    }
                    onShowMaterialRequested: assetId => {
                        if (!window.flushDrafts()) return;
                        if (window.clipId) {
                            window.clipId=""; window.multitrack=true;
                            assembly.revealMaterial(assetId);
                        } else {
                            window.refreshSources();
                            window.selectedAsset=window.assets.find(asset => asset.id===assetId) || window.selectedAsset;
                        }
                        editor.acceptedNarrationId="";
                    }
                }
                SoundAssemblyWorkspace {
                    id: assembly
                    waveActionsEnabled: !window.processing
                    inspectorSpaceAvailable: !window.assistantVisible
                    onInspectorSpaceRequested: window.assistantVisible = false
                    onRecordSourceRequested: recordingDialog.present()
                    onAudioRepairRequested: window.openAudioRepair("denoise")
                    onVoxDubbingRequested: if (!window.processing) dubbingDialog.present()
                    onDirtyChanged: if (dirty) { window.projectDirty = true; recoveryTimer.restart(); }
                    onEditClipRequested: function(asset, revision, clipId) {
                        if (!window.flushDrafts()) return;
                        window.clipAsset = asset; window.clipId = clipId; editor.projectDocument = revision; window.multitrack = false;
                    }
                }
            }
            Rectangle {
                visible: assistantDock.visible
                Layout.fillHeight: true
                implicitWidth: 1
                color: Theme.border
            }
            WaveAssistantDock {
                id: assistantDock
                visible: window.assistantVisible
                Layout.fillHeight: true
                shell: window
                editor: editor
                assembly: assembly
                onCloseRequested: window.assistantVisible = false
            }
        }
        Rectangle {
            visible: independentEditor.busy || !!independentEditor.errorText || !!window.notice
                || window.draftConflict || (window.projectDirty && !window.draftsRecoverable)
            Layout.fillWidth: true
            implicitHeight: Math.max(Theme.compactControlHeight, statusText.implicitHeight + Theme.spaceSm)
            color: Theme.chrome
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.border
            }
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spaceMd
                anchors.rightMargin: Theme.spaceMd
                BusyIndicator { visible: independentEditor.busy; running: visible; implicitWidth: 22; implicitHeight: 22 }
                Text {
                    id: statusText
                    objectName: "independentEditorStatus"
                    Layout.fillWidth: true
                    text: window.draftConflict ? window.recoveryStatusText : independentEditor.errorText || window.notice
                        || (independentEditor.busy ? qsTr("Working on your project…") : window.recoveryStatusText)
                    wrapMode: Text.WordWrap
                    color: independentEditor.errorText || window.draftConflict ? Theme.warningText : Theme.textMuted
                    font.pixelSize: Theme.fontSection
                }
            }
        }
    }
    DropArea {
        anchors.fill: parent
        enabled: !window.processing
        onDropped: drop => {
            if (!drop.hasUrls) return;
            if (!window.flushDrafts()) return;
            window.importAudioFiles(drop.urls); drop.acceptProposedAction();
        }
    }
    WaveRecordingDialog { id:recordingDialog; shell:window; assembly:assembly }
    WaveAudioEditDialog { id:audioEditDialog; shell:window; workspace:assembly; editor:editor }
    WaveExternalReview { id: externalReview; shell: window; workspace: assembly }
    Dialog {
        id: externalConnection
        objectName: "externalCodexConnection"
        title: qsTr("Connect external Codex")
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(440, parent.width - 32)
        padding: Theme.spaceLg
        modal: true
        background: Rectangle {
            radius: Theme.dialogRadius
            color: Theme.panelRaised
            border.color: Theme.borderStrong
        }
        contentItem: ColumnLayout {
            spacing: Theme.spaceMd
            Label {
                Layout.fillWidth: true
                text: qsTr("Register Wave in Codex and share this window’s multitrack selection. You can listen to and apply proposals in Wave.")
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
            }
            Label {
                Layout.fillWidth: true
                visible: text.length > 0
                text: waveExternalMcp.error
                color: Theme.warningText
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSm
                Item { Layout.fillWidth: true }
                EchoButton { text: qsTr("Cancel"); ghost: true; onClicked: externalConnection.close() }
                EchoButton {
                    objectName: "connectExternalCodex"
                    text: qsTr("Connect to Codex")
                    onClicked: {
                        if (waveExternalMcp.connectCodex()) {
                            window.notice = qsTr("Wave is connected. Open a new Codex conversation to use the selected timeline clip.");
                            externalConnection.close();
                        }
                    }
                }
            }
        }
    }
    AudioStreamImportDialog { id:streamImport; onFilesReady:files=>independentEditor.importAudio(files) }
    FileDialog {
        id: audioDialog; title: qsTr("Open audio"); fileMode: FileDialog.OpenFiles
        nameFilters: [backend.audioFileFilter, qsTr("All files (*)")]
        onAccepted: window.importAudioFiles(selectedFiles)
    }
    FileDialog {
        id: projectDialog; title: qsTr("Open project"); fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Wave and Echo projects (*.wave *.echo)")]
        onAccepted: independentEditor.launchProject(selectedFile)
    }
    FileDialog {
        id: voxResultDialog; title: qsTr("Open Vox result"); fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Vox result (result.json)")]
        onAccepted: window.openVoxResult(selectedFile)
    }
    FileDialog {
        id: saveDialog; title: qsTr("Save project"); fileMode: FileDialog.SaveFile
        nameFilters: [qsTr("Wave projects (*.wave)")]; defaultSuffix: "wave"
        onAccepted: independentEditor.saveProject(selectedFile)
        onRejected: window.closeAfterSave = false
    }
    Dialog {
        id: closeDialog
        objectName: "closeProjectDialog"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(420, parent.width - 32)
        padding: Theme.spaceLg
        modal: true
        focus: true
        title: qsTr("Save this project before closing?")
        header: null
        footer: null
        onOpened: cancelClose.forceActiveFocus()
        background: Rectangle {
            radius: Theme.dialogRadius
            color: Theme.panelRaised
            border.color: Theme.borderStrong
        }
        Overlay.modal: Rectangle { color: Theme.dialogScrim }
        contentItem: ColumnLayout {
            spacing: Theme.spaceSm
            Text {
                Layout.fillWidth: true
                text: closeDialog.title
                color: Theme.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
                wrapMode: Text.WordWrap
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("The saved project includes your audio sources and editing state.")
                color: Theme.textSecondary
                font.pixelSize: Theme.fontBody
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spaceSm
                spacing: Theme.spaceSm
                EchoButton {
                    text: qsTr("Discard changes")
                    ghost: true
                    textColor: Theme.destructiveText
                    onClicked: {
                        closeDialog.close();
                        window.finishClose();
                    }
                }
                Item { Layout.fillWidth: true }
                EchoButton {
                    id: cancelClose
                    text: qsTr("Cancel")
                    ghost: true
                    onClicked: closeDialog.close()
                }
                EchoButton {
                    text: qsTr("Save project")
                    onClicked: {
                        closeDialog.close();
                        window.closeAfterSave = window.saveProject(false);
                    }
                }
            }
        }
    }
}
