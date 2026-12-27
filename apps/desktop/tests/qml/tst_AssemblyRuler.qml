import QtQuick
import QtTest
import EchoDesktop

TestCase {
    name: "AssemblyRuler"
    visible: true
    width: 450
    height: 80
    when: windowShown

    Item {
        id: workspace
        property real scrollPosition: 40
        property real durationMillis: 4000
        property real tickStepSeconds: 1
        property real tickStepPixels: 100
        property int firstVisibleTick: 0
        property real playheadMillis: 0
        property var selectedTimeRange: null

        function laneXAtTime(time) { return Theme.timelineEndPadding + time / 10; }
        function timeAtLaneX(x) { return (x - Theme.timelineEndPadding) * 10; }
        function formatTime(time) { return String(time / 1000); }
        function seekTo(time) { playheadMillis = time; }
        function selectTimeRange(a, b) {
            selectedTimeRange = {start: Math.min(a, b), end: Math.max(a, b)};
        }
    }
    SoundAssemblyRuler {
        id: ruler
        workspace: workspace
        width: 440
        height: 34
    }

    function init() {
        workspace.playheadMillis = 0;
        workspace.selectedTimeRange = null;
    }

    function test_scrubbing_does_not_create_a_range() {
        mousePress(ruler, 76, 20, Qt.LeftButton);
        mouseMove(ruler, 176, 20, 10, Qt.LeftButton);
        mouseRelease(ruler, 176, 20, Qt.LeftButton);
        compare(workspace.playheadMillis, 2000);
        compare(workspace.selectedTimeRange, null);
    }

    function test_shift_drag_previews_then_commits_a_reverse_range_with_scroll() {
        mousePress(ruler, 226, 20, Qt.LeftButton, Qt.ShiftModifier);
        mouseMove(ruler, 76, 20, 10, Qt.LeftButton);
        compare(workspace.selectedTimeRange, null);
        compare(ruler.shownRange.start, 1000);
        compare(ruler.shownRange.end, 2500);
        mouseRelease(ruler, 76, 20, Qt.LeftButton, Qt.ShiftModifier);
        compare(workspace.selectedTimeRange.start, 1000);
        compare(workspace.selectedTimeRange.end, 2500);
        compare(workspace.playheadMillis, 0);
        verify(!ruler.selecting);
    }
}
