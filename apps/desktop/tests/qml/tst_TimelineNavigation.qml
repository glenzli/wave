import QtQuick
import QtQuick.Layouts
import QtTest
import EchoDesktop
TestCase {
    id: test
    name: "TimelineNavigation"
    width: 1000; height: 400; visible: true; when: windowShown
    property int plays: 0
    SoundAdjustmentDraft {
        id: draft
        asset: ({id:"long",path:"long.wav",durationMillis:7200000,trimStartMillis:0,trimEndMillis:7200000,fadeInMillis:0,fadeOutMillis:0,gainCentibels:0,lowCutHertz:0})
    }
    SoundEditorTimeline {
        id: timeline; anchors.fill: parent; draft: draft; waveformLevels: []
        sourceDurationMillis: draft.sourceDurationMillis; trimStartMillis: draft.trimStartMillis; trimEndMillis: draft.trimEndMillis
        fadeInMillis: 0; fadeOutMillis: 0; fadeInCurve: 0; fadeOutCurve: 0; gainCentibels: 0
        playbackPositionMillis: 3000; isPlaying: false
        onPlayPauseRequested: ++test.plays
        onTrimRequested: (start, end) => draft.setTrimRange(start, end)
        onEditGestureStarted: draft.beginGesture()
        onEditGestureFinished: draft.endGesture()
    }
    SignalSpy { id: trimEdits; target: timeline; signalName: "trimRequested" }
    SignalSpy { id: fadeEdits; target: timeline; signalName: "fadeRequested" }
    SignalSpy { id: seeks; target: timeline; signalName: "seekRequested" }
    RowLayout { id: testTransport; y: 350; width: parent.width; height: Theme.transportHeight }
    function init() {
        draft.resetFromAsset();timeline.clearTimeSelection();fadeEdits.clear();seeks.clear();plays=0;timeline.forceActiveFocus();
        timeline.alignedTimeAxisLeftInset = -1;
        timeline.alignedTimeAxisRightInset = -1;
    }
    function test_endpoint_gutters_keep_fade_handles_reachable() {
        timeline.fitAll();
        const surface = findChild(timeline, "sourceEditTrackSurface");
        const left = timeline.timeToX(0);
        const right = timeline.timeToX(timeline.sourceDurationMillis);
        compare(left, Theme.timelineEndPadding);
        compare(surface.width - right, Theme.timelineEndPadding);
        compare(timeline.xToTime(left), 0);
        compare(timeline.xToTime(right), timeline.sourceDurationMillis);

        const y = Math.round(timeline.gainToY(0));
        mousePress(surface, left - 10, y, Qt.LeftButton);
        mouseMove(surface, left + 20, y, 30);
        mouseRelease(surface, left + 20, y, Qt.LeftButton);
        verify(fadeEdits.count > 0);
        verify(fadeEdits.signalArguments[fadeEdits.count - 1][0] > 0);

        fadeEdits.clear();
        mousePress(surface, right + 10, y, Qt.LeftButton);
        mouseMove(surface, right - 20, y, 30);
        mouseRelease(surface, right - 20, y, Qt.LeftButton);
        verify(fadeEdits.count > 0);
        verify(fadeEdits.signalArguments[fadeEdits.count - 1][1] > 0);
    }
    function test_zoom_preserves_the_time_under_the_cursor() {
        timeline.fitAll();
        const time = timeline.sourceDurationMillis / 3;
        const x = timeline.timeToX(time);
        timeline.setZoomAround(x, 3, true);
        compare(timeline.xToTime(x), time);
        compare(timeline.xToTime(1), Math.round(timeline.viewStartMillis));
        timeline.fitAll();
    }
    function test_spectral_inspector_gutter_does_not_seek() {
        timeline.alignedTimeAxisLeftInset = 10;
        timeline.alignedTimeAxisRightInset = 286;
        timeline.fitAll();
        const surface = findChild(timeline, "sourceEditTrackSurface");
        mouseClick(surface, surface.width - 32, 40);
        compare(seeks.count, 0);
        mouseClick(surface, timeline.timeToX(3000000), 40);
        compare(seeks.count, 1);
    }
    function test_timeline_tools_can_follow_the_transport() {
        const tools = findChild(timeline, "waveTimelineTools");
        timeline.toolsHost = testTransport;
        tryCompare(tools, "parent", testTransport);
        mouseClick(findChild(testTransport, "exactTimeRangeButton"));
        tryCompare(timeline.exactTimeDialog, "visible", true);
        timeline.exactTimeDialog.close();
        timeline.toolsHost = null;
        tryVerify(() => tools.parent !== testTransport);
    }
    function test_trim_clamps_selection_and_clears_empty_loop() {
        timeline.selectionStartMillis=1000;timeline.selectionEndMillis=10000;timeline.hasTimeSelection=true;timeline.loopSelection=true;
        draft.setTrimRange(5000,8000);
        tryCompare(timeline,"selectionStartMillis",5000);compare(timeline.selectionEndMillis,8000);
        draft.setTrimRange(11000,15000);
        tryCompare(timeline,"hasTimeSelection",false);verify(!timeline.loopSelection);
    }
    function test_trim_drag_keeps_grab_offset_data() {
        return [
            { tag: "in", name: "sourceTrimInHandle", direction: 1 },
            { tag: "out", name: "sourceTrimOutHandle", direction: -1 }
        ];
    }
    function test_trim_drag_keeps_grab_offset(data) {
        timeline.fitAll();
        const surface = findChild(timeline, "sourceEditTrackSurface");
        const handle = findChild(timeline, data.name);
        const edgeX = () => handle.mapToItem(surface, handle.width / 2, 0).x;
        const center = edgeX();
        const pressX = Math.round(center + data.direction * 4);
        const y = Math.round(surface.height * 0.75);
        trimEdits.clear();
        mousePress(surface, pressX, y, Qt.LeftButton);
        for (const distance of [2, 4, 6, 8, 10, 9, 7]) {
            const delta = data.direction * distance;
            mouseMove(surface, pressX + delta, y, 8, Qt.LeftButton);
            fuzzyCompare(edgeX(), center + delta, 0.5,
                         "Trim edge should track " + delta + " px while held");
        }
        compare(trimEdits.count, 0);
        verify(!draft.dirty);
        mouseRelease(surface, pressX + data.direction * 7, y, Qt.LeftButton);
        compare(trimEdits.count, 1);
        verify(draft.canUndo && draft.dirty);
        draft.undo();
        verify(!draft.canUndo && !draft.dirty);
        fuzzyCompare(edgeX(), center, 0.5);
        draft.redo();
        fuzzyCompare(edgeX(), center + data.direction * 7, 0.5);
    }
    function test_trim_drag_reversal_preserves_source_edits_in_final_range() {
        timeline.fitAll();
        const surface = findChild(timeline, "sourceEditTrackSurface");
        const y = Math.round(surface.height * 0.75);
        draft.setSelectionState(100000, 200000, 1);
        const left = Math.round(timeline.timeToX(0));
        mousePress(surface, left, y, Qt.LeftButton);
        mouseMove(surface, left + 40, y, 20, Qt.LeftButton);
        mouseMove(surface, left + 8, y, 20, Qt.LeftButton);
        mouseRelease(surface, left + 8, y, Qt.LeftButton);
        verify(draft.trimStartMillis > 0 && draft.trimStartMillis < 100000);
        verify(draft.editSegments.some(segment => segment.state === 1
            && segment.sourceStartMillis === 100000 && segment.sourceEndMillis === 200000));
    }
    function test_trim_drag_escape_discards_preview_without_changing_selection() {
        timeline.fitAll();
        const surface = findChild(timeline, "sourceEditTrackSurface");
        const x = Math.round(timeline.timeToX(0));
        const y = Math.round(surface.height * 0.75);
        timeline.selectionStartMillis = 1000;
        timeline.selectionEndMillis = 2000;
        timeline.hasTimeSelection = true;
        trimEdits.clear();

        mousePress(surface, x, y, Qt.LeftButton);
        mouseMove(surface, x + 30, y, 20, Qt.LeftButton);
        verify(timeline.shownTrimStart > timeline.selectionEndMillis);
        keyClick(Qt.Key_Escape);
        compare(timeline.shownTrimStart, 0);
        mouseRelease(surface, x + 30, y, Qt.LeftButton);
        compare(trimEdits.count, 0);
        verify(!draft.canUndo && !draft.dirty);
        verify(timeline.hasTimeSelection);
        compare(timeline.selectionStartMillis, 1000);
        compare(timeline.selectionEndMillis, 2000);
    }
    function test_exact_range_button_on_long_source_only_changes_view_state() {
        const saved=JSON.stringify(draft.snapshot());
        mouseClick(findChild(timeline,"exactTimeRangeButton"));
        tryCompare(timeline.exactTimeDialog,"visible",true);
        findChild(timeline.exactTimeDialog,"exactTimeStart").text="1:59:01.123";
        findChild(timeline.exactTimeDialog,"exactTimeEnd").text="1:59:08.456";
        mouseClick(findChild(timeline.exactTimeDialog,"applyExactTime"));
        compare(timeline.selectionStartMillis,7141123);compare(timeline.selectionEndMillis,7148456);
        verify(timeline.viewStartMillis<=7141123 && timeline.viewEndMillis>=7148456);
        compare(JSON.stringify(draft.snapshot()),saved);verify(!draft.dirty);compare(plays,0);
    }
    function test_modified_keys_do_not_play_or_change_selection() {
        keyClick(Qt.Key_Space,Qt.ControlModifier);compare(plays,0);
        keyClick(Qt.Key_I,Qt.MetaModifier);verify(!timeline.hasTimeSelection);
        keyClick(Qt.Key_O,Qt.ControlModifier);verify(!timeline.hasTimeSelection);
        keyClick(Qt.Key_Space);compare(plays,1);
        keyClick(Qt.Key_I);verify(timeline.hasTimeSelection);compare(timeline.selectionStartMillis,3000);
    }
}
