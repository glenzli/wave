//! A document-oriented shell over the shared single-source and multitrack editors.
//! It never constructs Library browsing, scanning, or automatic analysis surfaces.
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import EchoDesktop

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
    readonly property string independentSmokeReport: waveVoxValidationPhase ? voxSmoke.reportJson : independentHandoffValidation ? handoffSmoke.reportJson : independentDisclosureValidation ? disclosureSmoke.reportJson : independentClickValidation ? clickSmoke.reportJson : independentAiValidation ? aiSmoke.reportJson : smoke.reportJson
    readonly property int independentSmokeStage: waveVoxValidationPhase ? voxSmoke.stage : independentHandoffValidation ? handoffSmoke.stage : independentDisclosureValidation ? disclosureSmoke.stage : independentClickValidation ? clickSmoke.stage : independentAiValidation ? aiSmoke.stage : smoke.stage
    IndependentEditorSmoke { id: smoke; shell: window; editor: editor; assembly: assembly; fixtureRoot: waveVoxValidationPhase || independentHandoffValidation || independentDisclosureValidation || independentAiValidation || independentClickValidation ? "" : independentSmokeRoot; reopening: independentSmokeReopen }
    IndependentAiSmoke { id: aiSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentAiValidation && !independentClickValidation && !independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    IndependentHandoffSmoke { id: handoffSmoke; shell: window; editor: editor; fixtureRoot: independentHandoffValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    IndependentVoxDubbingSmoke {id:voxSmoke;shell:window;assembly:assembly;dubbing:dubbingDialog;fixtureRoot:independentSmokeRoot;mode:waveVoxValidationMode;phase:waveVoxValidationPhase}
    VoxDubbingDialog { id: dubbingDialog; workspace: assembly; shell: window }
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
    property bool projectDirty: false
    readonly property bool draftsRecoverable: !draftConflict && !editor.dirty && !assembly.dirty
    readonly property bool draftConflict: editor.projectRevisionConflict || editor.sourceRevisionConflict || assembly.revisionConflict
    readonly property string recoveryStatusText: draftConflict
        ? qsTr("Conflicting edits are only in this window. Keep it open until you resolve the conflict.")
        : !draftsRecoverable ? qsTr("Your latest edits have not been saved yet.")
                             : qsTr("Changes are recoverable. Save the project to keep a portable copy.")
    property bool ready: false
    property bool allowClose: false
    property bool closeAfterSave: false
    property string notice: ""
    GeneratedMaterialMenu { id: emptyGenerationMenu }
    EchoSettingsDialog { id: settingsDialog }
    function openSettings(): void { settingsDialog.open(); }
    SourceDisclosureSmoke { id: disclosureSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    ClickRepairSmoke { id: clickSmoke; shell: window; editor: editor; fixtureRoot: !independentHandoffValidation && independentClickValidation && !independentDisclosureValidation ? independentSmokeRoot : ""; reopening: independentSmokeReopen }
    readonly property bool processing: generatedNarration.accepting || generatedSoundMaterial.accepting || clickAnalysis.running || selectionTranscription.running || independentEditor.busy || renderExporter.running || renderedSpectralWorkingCopy.running || soundAssemblyController.running || noiseProfile.running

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
            assembly.loadRevision(backend.createSoundAssembly(qsTr("Untitled project"), assets.map(value => value.id), assets.length <= 8 ? "layered" : "sequence"));
            projectDirty = true;
            assembly.sourcesVisible = true;
        }
        multitrack = true;
    }
    function saveProject(saveAs: bool): void {
        if (processing || !flushDrafts()) return;
        player.stop(); materialPlayer.stop();
        if (saveAs || !independentEditor.projectPath || !independentEditor.projectPath.toLowerCase().endsWith(".wave")) saveDialog.open();
        else independentEditor.saveProject(independentEditor.projectUrl);
    }
    function exportAudio(): void {
        if (processing) return;
        if (multitrack) assembly.exportMix(); else editor.openExport();
    }
    function finishClose(): void {
        assembly.historyDialog.close();
        independentEditor.finishSession(); allowClose = true; window.close();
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
        if (processing) { notice = qsTr("Finish or cancel the current operation before closing."); return; }
        contentItem.forceActiveFocus();
        if (projectDirty || editor.dirty || assembly.dirty) closeDialog.open();
        else finishClose();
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
            MenuItem { text: qsTr("Open project…"); onTriggered: projectDialog.open() }
            MenuItem { text: qsTr("Import Vox clip…"); enabled: !window.processing; onTriggered: voxResultDialog.open() }
            MenuSeparator {}
            MenuItem { text: qsTr("Save project"); enabled: !window.processing; onTriggered: window.saveProject(false) }
            MenuItem { text: qsTr("Save project as…"); enabled: !window.processing; onTriggered: window.saveProject(true) }
            MenuItem { text: qsTr("Export audio…"); enabled: window.selectedAsset !== null && !window.processing; onTriggered: window.exportAudio() }
            MenuSeparator {}
            MenuItem { text: qsTr("Close window"); onTriggered: window.close() }
            MenuSeparator {}
            MenuItem { text: qsTr("Settings"); onTriggered: window.openSettings() }
        }
    }
    header: IndependentTitleBar {
        readonly property var activeEditor: window.multitrack ? assembly : editor
        hostWindow: window
        projectName: independentEditor.projectPath ? independentEditor.projectPath.split("/").pop() : qsTr("Untitled project")
        dirty: window.projectDirty
        processing: window.processing
        hasSource: window.selectedAsset !== null
        multitrack: window.multitrack
        canUndo: activeEditor.canUndo
        canRedo: activeEditor.canRedo
        onSettingsRequested: window.openSettings()
        onUndoRequested: activeEditor.undo()
        onRedoRequested: activeEditor.redo()
        onWaveformRequested: if (window.flushDrafts()) { window.clipId = ""; window.multitrack = false; }
        onMultitrackRequested: window.showMultitrack()
        onOpenRequested: audioDialog.open()
        onSaveRequested: window.saveProject(false)
        onExportRequested: window.exportAudio()
    }
    ColumnLayout {
        anchors.fill: parent; spacing: 0
        Rectangle {
            visible: !window.multitrack && window.assets.length > 0 && !window.clipId
            Layout.fillWidth: true; implicitHeight: 42; color: Theme.panel
            RowLayout {
                anchors.fill: parent; anchors.leftMargin: 16; anchors.rightMargin: 16
                Text { text: qsTr("Project sources"); color: Theme.textMuted; font.pixelSize: Theme.fontMeta }
                EchoComboBox { Layout.preferredWidth: 400; model: window.assets.map(value => SoundSemantics.sourceTitle(value)); selectionIndex: window.assets.findIndex(value => window.selectedAsset && value.id === window.selectedAsset.id); enabled: !window.processing; onActivated: window.chooseSource(currentIndex) }
                Item { Layout.fillWidth: true }
                Text { text: qsTr("Original files stay unchanged"); color: Theme.textMuted; font.pixelSize: Theme.fontMeta }
            }
        }
        StackLayout {
            Layout.fillWidth: true; Layout.fillHeight: true
            enabled: !independentEditor.busy
            currentIndex: window.assets.length === 0 ? 0 : window.multitrack ? 2 : 1
            IndependentEditorHome {
                controller: independentEditor
                onOpenAudioRequested: audioDialog.open()
                onOpenProjectRequested: projectDialog.open()
                onGenerationRequested: anchor => emptyGenerationMenu.popup(anchor, 0, anchor.height)
            }
            SoundEditingWorkspace {
                id: editor
                asset: window.clipId ? window.clipAsset : window.selectedAsset
                projectClipId: window.clipId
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
                onVoxDubbingRequested: if (!window.processing) dubbingDialog.present()
                onDirtyChanged: if (dirty) { window.projectDirty = true; recoveryTimer.restart(); }
                onEditClipRequested: function(asset, revision, clipId) {
                    if (!window.flushDrafts()) return;
                    window.clipAsset = asset; window.clipId = clipId; editor.projectDocument = revision; window.multitrack = false;
                }
            }
        }
        Rectangle {
            visible: window.assets.length > 0 || independentEditor.busy || !!independentEditor.errorText || !!window.notice
            Layout.fillWidth: true
            implicitHeight: statusText.implicitHeight + 16
            color: Theme.chrome
            RowLayout {
                anchors.fill: parent; anchors.margins: 8
                BusyIndicator { visible: independentEditor.busy; running: visible; implicitWidth: 22; implicitHeight: 22 }
                Text { id: statusText; objectName: "independentEditorStatus"; Layout.fillWidth: true; text: window.draftConflict ? window.recoveryStatusText : independentEditor.errorText || window.notice || (independentEditor.busy ? qsTr("Working on your project…") : window.projectDirty ? window.recoveryStatusText : qsTr("Original files stay unchanged")); wrapMode: Text.WordWrap; color: independentEditor.errorText || window.draftConflict ? Theme.warningText : Theme.textMuted; font.pixelSize: Theme.fontMeta }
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
        id: closeDialog; anchors.centerIn: Overlay.overlay; modal: true; width: 460
        title: qsTr("Save this project before closing?")
        contentItem: Text { text: qsTr("The saved project includes your audio sources and editing state."); color: Theme.textPrimary; wrapMode: Text.WordWrap }
        footer: RowLayout {
            EchoButton { text: qsTr("Cancel"); ghost: true; onClicked: closeDialog.close() }
            EchoButton { text: qsTr("Discard changes"); ghost: true; onClicked: { closeDialog.close(); window.finishClose(); } }
            EchoButton { text: qsTr("Save project"); onClicked: { closeDialog.close(); window.closeAfterSave = true; window.saveProject(false); } }
        }
    }
}
