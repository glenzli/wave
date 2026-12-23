//! Opt-in portable-tool handoff consumer through the existing GUI owners.
import QtQuick
Item {
    id: smoke
    required property var shell
    required property var editor
    required property string fixtureRoot
    required property bool reopening
    property int stage: 0
    property int ticks: 0
    property string reportJson: ""
    property var facts: ({})
    function require(value, message) { if (!value) throw new Error(message); }
    function itemNamed(root, name) {
        if (root.objectName === name) return root;
        for (const child of root.children || []) {
            const found = itemNamed(child, name);
            if (found) return found;
        }
        return null;
    }
    function exportTo(name) {
        editor.openExport();
        editor.exportDialog.destination = 'file://' + fixtureRoot + '/' + name;
        const button = itemNamed(editor.exportDialog.contentItem, "startSoundExport");
        require(button && button.enabled, "GUI export action unavailable");
        button.clicked();
        require(!editor.dirty && !editor.exportDialog.saveErrorText,
                editor.exportDialog.saveErrorText || "GUI save-and-export did not checkpoint");
    }
    function checkSaved(gain) {
        const draft = editor.adjustment;
        require(draft.gainCentibels === gain && draft.trimStartMillis === 600 &&
                draft.trimEndMillis === 3400 && draft.fadeInMillis === 250 &&
                draft.fadeOutMillis === 400, "portable saved controls did not survive GUI open");
        require(!editor.dirty && !editor.sourceRevisionConflict, "portable state opened as a conflicting draft");
    }
    function checkConflictRecovery() {
        const draft = editor.adjustment;
        const selected = Object.assign({}, editor.asset);
        const saved = draft.copySnapshot(draft.snapshot());
        const base = Number(draft.baseAdjustmentRevision);
        draft.setGain(-1200);
        const pending = draft.copySnapshot(draft.snapshot());
        const history = draft._history.map(value => draft.copySnapshot(value));
        const index = draft._historyIndex;
        // Publish through the normal save owner, then restore the outstanding
        // stale window projection to exercise the real CAS rejection path.
        draft.setGain(-300); editor.save();
        require(!editor.dirty && draft.baseAdjustmentRevision > base, "competing GUI revision did not save");
        const winner = Number(draft.baseAdjustmentRevision);
        shell.selectedAsset = selected;
        draft.applySnapshot(pending); draft._savedSnapshot = saved;
        draft._history = history; draft._historyIndex = index; draft.baseAdjustmentRevision = base;
        editor.save();
        require(editor.dirty && editor.sourceRevisionConflict && draft.gainCentibels === -1200,
                "stale human draft overwrote its competing saved revision");
        require(!shell.flushDrafts(), "repeated stale human save bypassed CAS");
        const persisted = backend.listAssets().find(value => value.id === editor.asset.id);
        require(persisted.adjustmentRevision === winner && persisted.gainCentibels === -300,
                "rejected human save changed the Catalog winner");
        editor.projectReloadDialog.open(); editor.projectReloadDialog.reject();
        require(draft.sameSnapshot(draft.snapshot(), pending) && draft._historyIndex === index &&
                JSON.stringify(draft._history) === JSON.stringify(history), "cancelled conflict reload lost the human draft");
        editor.projectReloadDialog.open(); editor.projectReloadDialog.accept();
        require(!editor.dirty && !editor.sourceRevisionConflict && draft.gainCentibels === -300 &&
                Number(draft.baseAdjustmentRevision) === winner, "explicit human reload did not adopt the winner");
        require(!editor.canUndo && !editor.canRedo, "confirmed reload kept discarded edit history");
        draft.setGain(-600); editor.save(); checkSaved(-600);
        require(Number(draft.baseAdjustmentRevision) > winner, "fresh edit after conflict recovery did not save");
        facts.sourceConflict = {staleRejected:true,repeatedStaleRejected:true,winnerUnchanged:true,
                                cancelledReloadKeepsDraft:true,explicitReload:true,freshSave:true};
        facts.humanBaseRevision = Number(draft.baseAdjustmentRevision);
    }
    function step() {
        switch (stage) {
        case 0:
            if (!shell.ready || independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            require(shell.assets.length === 1 && !shell.multitrack, "handoff did not open as one private source");
            shell.chooseSource(0); stage = 1; break;
        case 1:
            if (!editor.hasAsset) return;
            checkSaved(reopening ? -900 : -600);
            facts.openedRevision = Number(editor.adjustment.baseAdjustmentRevision);
            facts.assetId = editor.asset.id;
            exportTo(reopening ? 'reopened.wav' : 'before-human.wav');
            stage = 2; break;
        case 2:
            if (renderExporter.running) return;
            require(renderExporter.hasResult && editor.exportDialog.outputAvailable,
                    renderExporter.errorText || "portable project GUI export failed");
            facts.firstExport = renderExporter.outputPath;
            editor.exportDialog.close();
            if (reopening) {
                reportJson = JSON.stringify({ok:true,reopening:true,facts:facts});
                return;
            }
            checkConflictRecovery();
            editor.adjustment.setGain(-900);
            require(editor.dirty, "human gain edit did not create a draft");
            editor.openExport(); editor.exportDialog.close();
            require(editor.dirty && !renderExporter.running &&
                    Number(editor.adjustment.baseAdjustmentRevision) === facts.humanBaseRevision,
                    "closing export dialog committed or lost the human draft");
            editor.undo(); require(editor.adjustment.gainCentibels === -600, "human undo lost the handoff state");
            editor.redo(); require(editor.adjustment.gainCentibels === -900, "human redo lost the new gain");
            exportTo('after-human.wav'); stage = 3; break;
        case 3:
            if (renderExporter.running) return;
            require(renderExporter.hasResult && editor.exportDialog.outputAvailable,
                    renderExporter.errorText || "human save-and-export failed");
            checkSaved(-900);
            require(Number(editor.adjustment.baseAdjustmentRevision) > facts.humanBaseRevision,
                    "human continuation reused the original saved revision");
            facts.humanRevision = Number(editor.adjustment.baseAdjustmentRevision);
            facts.humanExport = renderExporter.outputPath;
            facts.cancelKeptDraft = true; facts.undoRedo = true;
            editor.exportDialog.close();
            independentEditor.saveProject('file://' + fixtureRoot + '/human-edited.wave');
            stage = 4; break;
        case 4:
            if (independentEditor.busy) return;
            require(!independentEditor.errorText, independentEditor.errorText);
            require(independentEditor.projectPath.endsWith('/human-edited.wave'), "human project copy was not saved");
            facts.projectPath = independentEditor.projectPath;
            reportJson = JSON.stringify({ok:true,reopening:false,facts:facts}); break;
        }
    }
    Timer {
        interval: 200; repeat: true
        running: smoke.fixtureRoot.length > 0 && !smoke.reportJson
        onTriggered: {
            try { if (++smoke.ticks > 300) throw new Error('handoff GUI workflow timed out'); smoke.step(); }
            catch (error) { smoke.reportJson = JSON.stringify({ok:false,stage:smoke.stage,error:String(error),facts:smoke.facts}); }
        }
    }
}
