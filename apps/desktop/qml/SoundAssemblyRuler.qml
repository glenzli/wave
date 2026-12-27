//! Composition-time ruler. Scrubbing and range dragging share its coordinates.
import QtQuick

Item {
    id: ruler
    objectName: "assemblyRuler"
    required property var workspace
    property bool selecting: false
    property real anchorX: 0
    property real anchorMillis: 0
    property real dragMillis: 0
    readonly property var shownRange: selecting && anchorMillis !== dragMillis
        ? {start: Math.min(anchorMillis, dragMillis), end: Math.max(anchorMillis, dragMillis)}
        : workspace.selectedTimeRange
    clip: true

    function timeAt(x: real): real {
        const time = workspace.timeAtLaneX(x + workspace.scrollPosition);
        return Math.round(Math.max(0, Math.min(workspace.durationMillis, time)));
    }

    Rectangle {
        visible: !!ruler.shownRange
        x: ruler.shownRange ? ruler.workspace.laneXAtTime(ruler.shownRange.start) - ruler.workspace.scrollPosition : 0
        width: ruler.shownRange ? ruler.workspace.laneXAtTime(ruler.shownRange.end) - ruler.workspace.laneXAtTime(ruler.shownRange.start) : 0
        height: parent.height
        color: Qt.alpha(Theme.accent, 0.26)
    }
    Repeater {
        model: Math.ceil(ruler.width / ruler.workspace.tickStepPixels) + 2
        delegate: Item {
            required property int index
            readonly property int tick: ruler.workspace.firstVisibleTick + index
            x: Theme.timelineEndPadding + tick * ruler.workspace.tickStepPixels - ruler.workspace.scrollPosition
            width: 1
            height: ruler.height
            Rectangle {
                anchors.bottom: parent.bottom
                width: 1
                height: 9
                color: Theme.borderStrong
            }
            Text {
                x: parent.x + 5 + implicitWidth <= ruler.width - Theme.spaceXs ? 5 : -implicitWidth - 5
                y: 6
                text: ruler.workspace.tickStepSeconds < 1
                    ? (tick * ruler.workspace.tickStepSeconds).toFixed(1) + " s"
                    : ruler.workspace.formatTime(tick * ruler.workspace.tickStepSeconds * 1000)
                color: Theme.textMuted
                font.pixelSize: 9
                font.family: "Menlo"
            }
        }
    }
    Rectangle {
        x: ruler.workspace.laneXAtTime(ruler.workspace.playheadMillis) - ruler.workspace.scrollPosition - width / 2
        anchors.bottom: parent.bottom
        width: 8
        height: 8
        rotation: 45
        color: Theme.accent
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: ruler.selecting ? Qt.IBeamCursor : Qt.PointingHandCursor
        enabled: ruler.workspace.durationMillis > 0
        onPressed: mouse => {
            ruler.workspace.forceActiveFocus();
            ruler.selecting = (mouse.modifiers & Qt.ShiftModifier) !== 0;
            if (ruler.selecting) {
                ruler.anchorX = mouse.x;
                ruler.anchorMillis = ruler.timeAt(mouse.x);
                ruler.dragMillis = ruler.anchorMillis;
            } else {
                ruler.workspace.seekTo(ruler.timeAt(mouse.x));
            }
        }
        onPositionChanged: mouse => {
            if (!pressed)
                return;
            if (ruler.selecting)
                ruler.dragMillis = ruler.timeAt(mouse.x);
            else
                ruler.workspace.seekTo(ruler.timeAt(mouse.x));
        }
        onReleased: mouse => {
            if (ruler.selecting && Math.abs(mouse.x - ruler.anchorX) >= 3)
                ruler.workspace.selectTimeRange(ruler.anchorMillis, ruler.timeAt(mouse.x));
            ruler.selecting = false;
        }
        onCanceled: ruler.selecting = false
    }
}
