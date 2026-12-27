//! Timeline-aligned fader automation for the currently chosen track or bus.
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "SoundAutomation.js" as Automation
import "Timecode.js" as Timecode

Rectangle {
    id: lane
    objectName: "assemblyVolumeAutomation"
    required property var workspace
    implicitHeight: content.implicitHeight + 14
    color: Theme.panelRaised

    readonly property var targets: workspace.tracks.map(strip => ({strip, isBus: false, label: strip.name}))
        .concat(workspace.buses.map(strip => ({strip, isBus: true, label: qsTr("Bus · %1").arg(strip.name)})))
    readonly property int targetIndex: Math.max(0, targets.findIndex(item =>
        item.strip.id === workspace.volumeAutomationStripId && item.isBus === workspace.volumeAutomationIsBus))
    readonly property var strip: targets[targetIndex] ? targets[targetIndex].strip : null
    readonly property string stripId: strip ? strip.id : ""
    readonly property bool isBus: !!strip && targets[targetIndex].isBus
    readonly property var automation: strip && strip.volumeAutomation
        ? strip.volumeAutomation : ({enabled: false, points: []})
    readonly property var points: automation.points
    readonly property int pointLimit: workspace.volumeAutomationPointLimit
    readonly property bool editable: !!strip && !soundAssemblyController.running
    readonly property real scrollPosition: workspace.scrollPosition
    readonly property real pixelsPerSecond: workspace.pixelsPerSecond
    readonly property int minimumGain: -9600
    readonly property int maximumGain: 1200
    property int selectedTime: -1
    readonly property int selectedIndex: points.findIndex(point => point.timelineMillis === selectedTime)
    readonly property var selectedPoint: selectedIndex < 0 ? null : points[selectedIndex]
    property var dragPoint: null
    readonly property var displayedPoints: dragPoint ? points.map(point =>
        point.timelineMillis === dragPoint.previousTime ? dragPoint : point) : points

    readonly property string targetKey: (isBus ? "bus/" : "track/") + stripId
    onTargetKeyChanged: {
        selectedTime = -1;
        dragPoint = null;
    }
    onDisplayedPointsChanged: graph.requestPaint()
    onScrollPositionChanged: graph.requestPaint()
    onPixelsPerSecondChanged: graph.requestPaint()
    onAutomationChanged: graph.requestPaint()

    function xAt(time: real): real {
        return workspace.laneXAtTime(time) - scrollPosition;
    }
    function yAt(gain: real): real {
        return 8 + (maximumGain - gain) * (plot.height - 16) / (maximumGain - minimumGain);
    }
    function timeAt(x: real): int {
        return Math.round(Math.max(0, Math.min(workspace.durationMillis, workspace.timeAtLaneX(x + scrollPosition))));
    }
    function gainAtY(y: real): int {
        const gain = maximumGain - (y - 8) * (maximumGain - minimumGain) / (plot.height - 16);
        return Math.max(minimumGain, Math.min(maximumGain, Math.round(gain)));
    }
    function boundedTime(time: int, index: int): int {
        const minimum = index > 0 ? points[index - 1].timelineMillis + 1 : 0;
        const maximum = index >= 0 && index + 1 < points.length
            ? points[index + 1].timelineMillis - 1 : workspace.durationMillis;
        return Math.max(minimum, Math.min(maximum, time));
    }
    function changePoint(time: int, gain: int, previousTime: int): void {
        if (!editable)
            return;
        const updated = Automation.setVolumePoint(points, time, gain, pointLimit, previousTime);
        if (!updated)
            return;
        workspace.applyVolumeAutomation(stripId, {enabled: automation.enabled || !points.length, points: updated}, isBus);
        selectedTime = time;
    }
    function addAtPlayhead(): void {
        const time = Math.round(workspace.playheadMillis);
        changePoint(time, Math.round(Automation.gainAt(points, time, "timelineMillis")), time);
    }
    function deletePoint(): void {
        if (!editable || !selectedPoint)
            return;
        const remaining = points.filter(point => point.timelineMillis !== selectedTime);
        workspace.applyVolumeAutomation(stripId, {enabled: automation.enabled && !!remaining.length, points: remaining}, isBus);
        selectedTime = -1;
    }

    ColumnLayout {
        id: content
        anchors.fill: parent
        anchors.topMargin: 7
        anchors.bottomMargin: 7
        spacing: 6

        Item {
            id: automationRow
            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(106, legend.implicitHeight)
            ColumnLayout {
                id: legend
                x: 10
                width: Math.max(0, lane.workspace.trackHeaderWidth - 20)
                spacing: 5
                Text {
                    text: qsTr("Volume automation")
                    font.pixelSize: Theme.fontSection
                    color: Theme.textPrimary
                }
                EchoComboBox {
                    objectName: "volumeAutomationTarget"
                    Layout.fillWidth: true
                    textRole: "label"
                    model: lane.targets
                    selectionIndex: lane.targetIndex
                    Accessible.name: qsTr("Automation target")
                    onActivated: index => lane.workspace.openVolumeAutomation(model[index].strip.id, model[index].isBus)
                }
                EchoCheckBox {
                    objectName: "volumeAutomationRead"
                    text: qsTr("Read automation")
                    checked: lane.automation.enabled
                    enabled: lane.editable && lane.points.length > 0
                    onToggled: lane.workspace.applyVolumeAutomation(lane.stripId, {enabled: checked, points: lane.points}, lane.isBus)
                }
            }
            Rectangle {
                id: plot
                x: lane.workspace.trackHeaderWidth
                width: Math.max(0, automationRow.width - x)
                height: automationRow.height
                color: Theme.panelInset
                clip: true
                Canvas {
                    id: graph
                    anchors.fill: parent
                    onWidthChanged: requestPaint()
                    onHeightChanged: requestPaint()
                    onPaint: {
                        const ctx = getContext("2d");
                        ctx.clearRect(0, 0, width, height);
                        ctx.strokeStyle = Theme.borderStrong;
                        ctx.lineWidth = 1;
                        ctx.beginPath();
                        ctx.moveTo(0, lane.yAt(0));
                        ctx.lineTo(width, lane.yAt(0));
                        ctx.stroke();
                        const points = lane.displayedPoints;
                        if (!points.length) return;
                        const start = lane.workspace.timeAtLaneX(lane.scrollPosition);
                        const end = lane.workspace.timeAtLaneX(lane.scrollPosition + width);
                        ctx.strokeStyle = lane.automation.enabled ? Theme.accent : Theme.textMuted;
                        ctx.lineWidth = 2;
                        ctx.beginPath();
                        ctx.moveTo(0, lane.yAt(Automation.gainAt(points, start, "timelineMillis")));
                        for (const point of points) {
                            if (point.timelineMillis >= start && point.timelineMillis <= end)
                                ctx.lineTo(lane.xAt(point.timelineMillis), lane.yAt(point.gainCentibels));
                        }
                        ctx.lineTo(width, lane.yAt(Automation.gainAt(points, end, "timelineMillis")));
                        ctx.stroke();
                    }
                }
                Rectangle {
                    x: lane.xAt(lane.workspace.playheadMillis)
                    width: 1
                    height: parent.height
                    color: Theme.accent
                    opacity: 0.45
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: mouse => lane.workspace.seekTo(lane.timeAt(mouse.x))
                    onDoubleClicked: mouse => {
                        const time = lane.timeAt(mouse.x);
                        lane.changePoint(time, lane.gainAtY(mouse.y), time);
                    }
                }
                Repeater {
                    model: lane.points
                    delegate: Rectangle {
                        id: keyframe
                        required property var modelData
                        required property int index
                        readonly property int time: modelData.timelineMillis
                        readonly property var displayPoint: lane.dragPoint && lane.dragPoint.previousTime === time ? lane.dragPoint : modelData
                        x: lane.xAt(displayPoint.timelineMillis) - width / 2
                        y: lane.yAt(displayPoint.gainCentibels) - height / 2
                        visible: x + width >= 0 && x <= plot.width
                        width: 12
                        height: 12
                        radius: 3
                        color: lane.selectedTime === time ? Theme.accent : Theme.panelRaised
                        border.color: lane.automation.enabled ? Theme.accent : Theme.textMuted
                        border.width: 2
                        activeFocusOnTab: visible
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Volume point at %1").arg(Timecode.format(time))
                        Accessible.onPressAction: lane.selectedTime = time
                        Keys.onDeletePressed: {
                            lane.selectedTime = time;
                            lane.deletePoint();
                        }
                        MouseArea {
                            id: gesture
                            anchors.fill: parent
                            enabled: lane.editable
                            cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                            property point origin
                            onPressed: mouse => {
                                keyframe.forceActiveFocus();
                                lane.selectedTime = keyframe.time;
                                origin = mapToItem(plot, mouse.x, mouse.y);
                            }
                            onPositionChanged: mouse => {
                                if (!pressed) return;
                                const moved = mapToItem(plot, mouse.x, mouse.y);
                                const time = lane.boundedTime(lane.timeAt(
                                    lane.xAt(keyframe.time) + moved.x - origin.x), keyframe.index);
                                const gain = lane.gainAtY(lane.yAt(keyframe.modelData.gainCentibels) + moved.y - origin.y);
                                lane.dragPoint = {previousTime: keyframe.time, timelineMillis: time, gainCentibels: gain};
                            }
                            onReleased: {
                                const point = lane.dragPoint;
                                lane.dragPoint = null;
                                if (point)
                                    lane.changePoint(point.timelineMillis, point.gainCentibels, point.previousTime);
                            }
                            onCanceled: lane.dragPoint = null
                        }
                    }
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 10
            Layout.rightMargin: 10
            spacing: 8
            EchoButton {
                objectName: "addVolumePoint"
                text: qsTr("Add at playhead")
                compact: true
                enabled: lane.editable && lane.points.length < lane.pointLimit
                onClicked: lane.addAtPlayhead()
            }
            Text { text: qsTr("Time (s)"); color: Theme.textSecondary; font.pixelSize: Theme.fontMeta }
            EchoTimeSpinBox {
                objectName: "volumePointTime"
                Accessible.name: qsTr("Volume point time")
                to: lane.workspace.durationMillis
                value: lane.selectedPoint ? lane.selectedPoint.timelineMillis : 0
                enabled: lane.editable && !!lane.selectedPoint
                onValueModified: lane.changePoint(lane.boundedTime(value, lane.selectedIndex),
                    lane.selectedPoint.gainCentibels, lane.selectedTime)
            }
            Text { text: qsTr("Fader offset (dB)"); color: Theme.textSecondary; font.pixelSize: Theme.fontMeta }
            EchoValueSpinBox {
                objectName: "volumePointGain"
                Accessible.name: qsTr("Fader offset (dB)")
                from: lane.minimumGain
                to: lane.maximumGain
                stepSize: 50
                value: lane.selectedPoint ? lane.selectedPoint.gainCentibels : 0
                enabled: lane.editable && !!lane.selectedPoint
                textFromValue: (value, locale) => Number(value / 100).toLocaleString(locale, "f", 2)
                valueFromText: (text, locale) => Math.round(Number.fromLocaleString(locale, text) * 100)
                validator: DoubleValidator {
                    bottom: lane.minimumGain / 100; top: lane.maximumGain / 100; decimals: 2
                }
                onValueModified: lane.changePoint(lane.selectedTime, value, lane.selectedTime)
            }
            EchoButton {
                objectName: "deleteVolumePoint"
                text: qsTr("Delete point")
                compact: true
                ghost: true
                enabled: lane.editable && !!lane.selectedPoint
                onClicked: lane.deletePoint()
            }
            Item { Layout.fillWidth: true }
        }
    }
}
