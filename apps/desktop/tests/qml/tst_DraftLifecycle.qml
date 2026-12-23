import QtQuick
import QtTest
import EchoDesktop

TestCase {
    id: test
    name: "DraftLifecycle"
    property int dirtyPublications: 0
    SoundAdjustmentDraft {
        id: draft
        asset: null
        onDirtyChanged: if (dirty) ++test.dirtyPublications
    }
    function test_loading_sources_never_publishes_an_edit() {
        draft.asset = null;
        dirtyPublications = 0;
        draft.asset = {id: "one", path: "one.wav", durationMillis: 10000, adjustmentRevision: 1, gainCentibels: -200, trimStartMillis: 0, fadeInMillis: 0, fadeOutMillis: 0, lowCutHertz: 0};
        verify(!draft.dirty);
        compare(dirtyPublications, 0);
        draft.asset = {id: "two", path: "two.wav", durationMillis: 20000, adjustmentRevision: 4, gainCentibels: -600, trimStartMillis: 0, fadeInMillis: 0, fadeOutMillis: 0, lowCutHertz: 0};
        verify(!draft.dirty);
        compare(dirtyPublications, 0);
        draft.setGain(-900);
        verify(draft.dirty);
        compare(dirtyPublications, 1);
        draft.undo();
        verify(!draft.dirty);
        draft.redo();
        verify(draft.dirty);
        draft.markSaved();
        verify(!draft.dirty);
        dirtyPublications = 0;
        draft.resetFromAsset();
        verify(!draft.dirty);
        compare(dirtyPublications, 0);
    }
    function source(revision, gain) {
        return {id:"shared", path:"source.wav", durationMillis:10000, adjustmentRevision:revision,
                gainCentibels:gain, trimStartMillis:0, fadeInMillis:0, fadeOutMillis:0, lowCutHertz:0};
    }
    function test_external_revision_preserves_unsaved_draft_data() {
        return [{tag:"independent", retain:true}, {tag:"library", retain:false}];
    }
    function test_external_revision_preserves_unsaved_draft(data) {
        draft.asset=null; draft.retainHistoryOnSave=data.retain;
        draft.asset=source(1,-200); draft.setGain(-900);
        const history=JSON.stringify(draft._history), index=draft._historyIndex;
        draft.asset=source(2,-600);
        compare(draft.gainCentibels,-900);
        verify(draft.dirty);
        compare(draft.baseAdjustmentRevision,1);
        verify(draft.revisionConflict);
        compare(JSON.stringify(draft._history),history);
        compare(draft._historyIndex,index);
        draft.undo(); compare(draft.gainCentibels,-200);
        draft.redo(); compare(draft.gainCentibels,-900);
        compare(draft.baseAdjustmentRevision,1);
        draft.resetFromAsset();
        compare(draft.gainCentibels,-600);
        compare(draft.baseAdjustmentRevision,2);
        verify(!draft.revisionConflict && !draft.dirty && !draft.canUndo);
    }
    function test_equal_external_revision_is_not_our_save_acknowledgement() {
        draft.asset=null; draft.retainHistoryOnSave=true;
        draft.asset=source(1,-200); draft.setGain(-600);
        draft.asset=source(2,-600);
        verify(draft.dirty, "another writer's matching graph must not acknowledge this draft");
        verify(draft.canUndo);
    }

    function test_own_save_acknowledgement_preserves_history_and_current_base() {
        draft.asset=null; draft.retainHistoryOnSave=true;
        draft.asset=source(1,-200); draft.setGain(-600);
        const history=JSON.stringify(draft._history);
        draft.publishing=true;
        draft.acknowledgeSavedRevision(2);
        draft.asset=source(2,-600);
        verify(draft.markSourceSaved()); draft.publishing=false;
        verify(!draft.dirty && !draft.revisionConflict);
        compare(JSON.stringify(draft._history),history);
        draft.undo(); compare(draft.gainCentibels,-200);
        compare(draft.baseAdjustmentRevision,2);
        draft.redo(); compare(draft.gainCentibels,-600);
        compare(draft.baseAdjustmentRevision,2);
    }

    function test_newer_revision_during_publication_keeps_local_history() {
        draft.asset=null; draft.retainHistoryOnSave=true;
        draft.asset=source(1,-200); draft.setGain(-600);
        const history=JSON.stringify(draft._history), index=draft._historyIndex;
        draft.publishing=true;
        draft.acknowledgeSavedRevision(2);
        draft.asset=source(3,-900);
        compare(draft.gainCentibels,-600);
        compare(draft.baseAdjustmentRevision,2);
        compare(JSON.stringify(draft._history),history);
        compare(draft._historyIndex,index);
        verify(draft.dirty && draft.revisionConflict);
        verify(!draft.markSourceSaved());
        draft.publishing=false;
    }

    function test_rejected_save_without_asset_refresh_stays_conflicted() {
        draft.asset=null; draft.retainHistoryOnSave=true;
        draft.asset=source(1,-200); draft.setGain(-600);
        draft.saveConflicted=true;
        verify(draft.revisionConflict);
        draft.undo();
        verify(draft.revisionConflict);
        draft.asset=source(1,-200);
        verify(draft.revisionConflict);
        draft.resetFromAsset();
        verify(!draft.revisionConflict && !draft.canUndo);
    }

}
