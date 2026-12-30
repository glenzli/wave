//! Direct-manipulation owner for one adjustment draft. Viewport state,
//! timeline projection, pointer gestures, and their transient readouts stay
//! here; persistence and playback lifecycle remain in SoundEditingWorkspace.

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop

Rectangle {
    id: timeline

    required property var waveformData
    readonly property alias waveformTrack: sourceWaveform
    property bool waveformPreparing: false
    required property int sourceDurationMillis
    required property int trimStartMillis
    required property int trimEndMillis
    required property int fadeInMillis
    required property int fadeOutMillis
    required property int fadeInCurve
    required property int fadeOutCurve
    required property int gainCentibels
    required property int playbackPositionMillis
    required property bool isPlaying
    required property var draft
    property Item toolsHost: null
    property real alignedTimeAxisLeftInset: -1
    property real alignedTimeAxisRightInset: -1

    property real zoomFactor: 1.0
    property real viewStartMillis: 0.0
    property bool followPlayhead: true
    property bool loopSelection: false
    property bool hasTimeSelection: false
    property int selectionStartMillis: 0
    property int selectionEndMillis: 0
    property string activeGesture: ""
    property string gestureReadout: ""
    property bool previewTrimIn: false
    property int trimPreviewMillis: 0

    readonly property string sourceContext: draft.asset ? String(draft.asset.id) + ":" + String(draft.asset.path) : ""
    readonly property int shownTrimStart: activeGesture === "trim" && previewTrimIn ? trimPreviewMillis : trimStartMillis
    readonly property int shownTrimEnd: activeGesture === "trim" && !previewTrimIn ? trimPreviewMillis : trimEndMillis
    readonly property int shownTrimDuration: Math.max(0, shownTrimEnd - shownTrimStart)
    readonly property int shownFadeIn: Math.min(fadeInMillis, shownTrimDuration)
    readonly property int shownFadeOut: Math.min(fadeOutMillis, shownTrimDuration - shownFadeIn)
    readonly property real maximumZoomFactor: Math.max(1, Math.min(4096, sourceDurationMillis / 1000))
    readonly property real viewDurationMillis: sourceDurationMillis > 0 ? sourceDurationMillis / Math.max(1, zoomFactor) : 1
    readonly property real viewEndMillis: Math.min(sourceDurationMillis, viewStartMillis + viewDurationMillis)
    readonly property real maximumViewStartMillis: Math.max(0, sourceDurationMillis - viewDurationMillis)
    readonly property int minimumSelectionMillis: Math.min(1000, Math.max(50, Math.round(sourceDurationMillis / 10000)))
    readonly property real viewStartRatio: sourceDurationMillis > 0 ? viewStartMillis / sourceDurationMillis : 0
    readonly property real viewEndRatio: sourceDurationMillis > 0 ? viewEndMillis / sourceDurationMillis : 1
    readonly property real defaultTimeAxisInset: Math.min(Theme.timelineEndPadding, trackSurface.width / 4)
    readonly property real timeAxisStart: alignedTimeAxisLeftInset < 0 ? defaultTimeAxisInset
        : Math.min(alignedTimeAxisLeftInset, trackSurface.width)
    readonly property real timeAxisRightInset: alignedTimeAxisRightInset < 0 ? defaultTimeAxisInset
        : Math.min(alignedTimeAxisRightInset, trackSurface.width - timeAxisStart)
    readonly property real timeAxisWidth: trackSurface.width - timeAxisStart - timeAxisRightInset
    readonly property real timeAxisEnd: timeAxisStart + timeAxisWidth
    readonly property bool hasAuthoredEnvelope: gainCentibels !== 0 || shownFadeIn > 0 || shownFadeOut > 0
    readonly property color envelopeInk: hasAuthoredEnvelope || activeGesture === "gain" || activeGesture === "fade"
        ? Theme.accent : Theme.borderStrong
    readonly property int tickIntervalMillis: chooseTickInterval()
    readonly property int firstTickMillis: tickIntervalMillis > 0 ? Math.ceil(viewStartMillis / tickIntervalMillis) * tickIntervalMillis : 0
    readonly property int tickCount: tickIntervalMillis > 0 ? Math.ceil(viewDurationMillis / tickIntervalMillis) + 2 : 0
    readonly property bool showNavigator: zoomFactor > 1 && height >= 250

    signal trimRequested(int startMillis, int endMillis)
    signal fadeRequested(int fadeInMillis, int fadeOutMillis)
    signal gainRequested(int gainCentibels)
    signal seekRequested(int millis)
    signal playPauseRequested
    signal editGestureStarted
    signal editGestureFinished
    signal undoRequested
    signal redoRequested

    implicitHeight: 440
    color: Theme.panelRaised
    clip: true
    focus: true

    function clamp(value: real, minimum: real, maximum: real): real {
        return Math.max(minimum, Math.min(maximum, value));
    }

    function formatTime(millis: real, detailed: bool): string {
        const safeMillis = Math.max(0, Math.round(millis));
        const totalSeconds = Math.floor(safeMillis / 1000);
        const hours = Math.floor(totalSeconds / 3600);
        const minutes = Math.floor((totalSeconds % 3600) / 60);
        const seconds = totalSeconds % 60;
        const tenths = Math.floor((safeMillis % 1000) / 100);
        if (hours > 0) {
            return hours + ":" + String(minutes).padStart(2, "0") + ":" + String(seconds).padStart(2, "0") + (detailed ? "." + tenths : "");
        }
        return minutes + ":" + String(seconds).padStart(2, "0") + (detailed ? "." + tenths : "");
    }

    function formatGain(centibels: int): string {
        return (centibels >= 0 ? "+" : "") + (centibels / 100).toFixed(1) + " dB";
    }

    function curveValue(progress: real, curve: int): real {
        const bounded = clamp(progress, 0, 1);
        if (curve === 1) {
            return bounded * bounded * (3 - 2 * bounded);
        }
        if (curve === 2) {
            return Math.sin(bounded * Math.PI / 2);
        }
        return bounded;
    }

    function appendEnvelopePath(context: var, beginWithMove: bool): void {
        const startX = timeToX(shownTrimStart);
        const endX = timeToX(shownTrimEnd);
        const fadeInX = timeToX(shownTrimStart + shownFadeIn);
        const fadeOutX = timeToX(shownTrimEnd - shownFadeOut);
        const gainY = gainToY(gainCentibels);
        const silenceY = trackSurface.height - 18;
        const startY = shownFadeIn > 0 ? silenceY : gainY;
        if (beginWithMove)
            context.moveTo(startX, startY);
        else
            context.lineTo(startX, startY);

        if (shownFadeIn > 0) {
            for (let index = 1; index <= 32; ++index) {
                const progress = index / 32;
                const amplitude = curveValue(progress, fadeInCurve);
                context.lineTo(startX + (fadeInX - startX) * progress, silenceY + (gainY - silenceY) * amplitude);
            }
        }
        context.lineTo(fadeOutX, gainY);
        if (shownFadeOut > 0) {
            for (let index = 1; index <= 32; ++index) {
                const progress = index / 32;
                const amplitude = curveValue(1 - progress, fadeOutCurve);
                context.lineTo(fadeOutX + (endX - fadeOutX) * progress, silenceY + (gainY - silenceY) * amplitude);
            }
        } else {
            context.lineTo(endX, gainY);
        }
    }

    function chooseTickInterval(): int {
        const candidates = [100, 250, 500, 1000, 2000, 5000, 10000, 15000, 30000, 60000, 120000, 300000, 600000, 1800000, 3600000];
        const target = viewDurationMillis / Math.max(2, timeAxisWidth / 90);
        for (let index = 0; index < candidates.length; ++index) {
            if (candidates[index] >= target) {
                return candidates[index];
            }
        }
        return candidates[candidates.length - 1];
    }

    function timeToX(millis: real): real {
        if (viewDurationMillis <= 0) {
            return timeAxisStart;
        }
        return timeAxisStart + (millis - viewStartMillis) / viewDurationMillis * timeAxisWidth;
    }

    function xToTime(x: real): int {
        if (timeAxisWidth <= 0) {
            return 0;
        }
        // Hold the edge time across its gutter and retain motion from captured drags beyond the widget.
        const position = clamp(x - timeAxisStart, 0, timeAxisWidth);
        const overshoot = x - clamp(x, 0, trackInput.width);
        const millis = viewStartMillis + (position + overshoot) / timeAxisWidth * viewDurationMillis;
        return Math.round(clamp(millis, 0, sourceDurationMillis));
    }

    function gainToY(centibels: int): real {
        const top = 22;
        const bottom = Math.max(top + 1, trackSurface.height - 22);
        const normalized = (1200 - clamp(centibels, -2400, 1200)) / 3600;
        return top + normalized * (bottom - top);
    }

    function yToGain(y: real): int {
        const top = 22;
        const bottom = Math.max(top + 1, trackSurface.height - 22);
        const normalized = clamp((y - top) / (bottom - top), 0, 1);
        return Math.round((1200 - normalized * 3600) / 50) * 50;
    }

    function setViewStart(millis: real, manual: bool): void {
        viewStartMillis = clamp(millis, 0, maximumViewStartMillis);
        if (manual) {
            followPlayhead = false;
        }
    }

    function setZoomAround(anchorX: real, requestedZoom: real, manual: bool): void {
        if (sourceDurationMillis <= 0 || timeAxisWidth <= 0) {
            return;
        }
        const anchorRatio = clamp((anchorX - timeAxisStart) / timeAxisWidth, 0, 1);
        const anchorTime = viewStartMillis + anchorRatio * viewDurationMillis;
        zoomFactor = clamp(requestedZoom, 1, maximumZoomFactor);
        const nextDuration = sourceDurationMillis / zoomFactor;
        viewStartMillis = clamp(anchorTime - anchorRatio * nextDuration, 0, Math.max(0, sourceDurationMillis - nextDuration));
        if (manual) {
            followPlayhead = false;
        }
    }

    function fitAll(): void {
        zoomFactor = 1;
        viewStartMillis = 0;
        followPlayhead = true;
    }

    function fitSelection(): void {
        const start = hasTimeSelection ? selectionStartMillis : trimStartMillis;
        const end = hasTimeSelection ? selectionEndMillis : trimEndMillis;
        if (sourceDurationMillis <= 0 || end <= start) {
            return;
        }
        const selected = end - start;
        const paddedDuration = Math.min(sourceDurationMillis, selected * 1.18);
        zoomFactor = clamp(sourceDurationMillis / Math.max(1, paddedDuration), 1, maximumZoomFactor);
        const actualDuration = sourceDurationMillis / zoomFactor;
        viewStartMillis = clamp(start - (actualDuration - selected) / 2, 0, Math.max(0, sourceDurationMillis - actualDuration));
        followPlayhead = false;
    }

    function scrollBy(deltaMillis: real, manual: bool): void {
        setViewStart(viewStartMillis + deltaMillis, manual);
    }

    function beginGesture(kind: string, readout: string): void {
        activeGesture = kind;
        gestureReadout = readout;
        forceActiveFocus();
        editGestureStarted();
    }

    function endGesture(): void {
        activeGesture = "";
        gestureReadout = "";
        editGestureFinished();
    }

    function finishTrim(apply: bool): void {
        if (activeGesture !== "trim")
            return;
        const start = shownTrimStart;
        const end = shownTrimEnd;
        activeGesture = "";
        gestureReadout = "";
        // Rebasing segments and masks only once also preserves them if the drag reverses.
        if (apply && (start !== trimStartMillis || end !== trimEndMillis))
            trimRequested(start, end);
    }

    readonly property alias exactTimeDialog: timeRange
    TimeRangeDialog {
        id: timeRange
        minimumMillis: timeline.trimStartMillis; maximumMillis: timeline.trimEndMillis
        contextKey: timeline.sourceContext
        onRequested: (start,end) => timeline.selectExactRange(start,end)
    }
    function presentExactRange(): void {
        timeRange.present(hasTimeSelection ? selectionStartMillis : trimStartMillis,
                          hasTimeSelection ? selectionEndMillis : trimEndMillis);
    }
    function selectExactRange(start: real, end: real): bool {
        if (!Number.isFinite(start) || !Number.isFinite(end) || start < trimStartMillis || end > trimEndMillis || end <= start) return false;
        const first = Math.round(start), last = Math.round(end);
        if (last <= first) return false;
        selectionStartMillis = first; selectionEndMillis = last;
        hasTimeSelection = true; fitSelection(); forceActiveFocus(); return true;
    }
    function constrainSelection(): void {
        if (!hasTimeSelection) return;
        const start = Math.max(trimStartMillis, selectionStartMillis);
        const end = Math.min(trimEndMillis, selectionEndMillis);
        if (end <= start) { clearTimeSelection(); return; }
        selectionStartMillis = start; selectionEndMillis = end;
    }
    function clearTimeSelection(): void {
        hasTimeSelection = false;
        selectionStartMillis = 0;
        selectionEndMillis = 0;
        loopSelection = false;
    }

    function runSourceEditCommand(command: string): bool {
        if (command !== "split" && !hasTimeSelection)
            return false;
        draft.beginGesture();
        if (command === "split") {
            if (hasTimeSelection)
                draft.splitSelection(selectionStartMillis, selectionEndMillis);
            else
                draft.splitAt(playbackPositionMillis);
        } else if (command === "hide") {
            draft.setSelectionState(selectionStartMillis, selectionEndMillis, 2);
        } else if (command === "mute") {
            draft.setSelectionState(selectionStartMillis, selectionEndMillis, 1);
        } else if (command === "restore") {
            draft.setSelectionState(selectionStartMillis, selectionEndMillis, 0);
        }
        draft.endGesture();
        return true;
    }

    function setSelectionBoundary(millis: int, isStart: bool): void {
        const value = Math.round(clamp(millis, trimStartMillis, trimEndMillis));
        if (!hasTimeSelection) {
            selectionStartMillis = isStart ? value : trimStartMillis;
            selectionEndMillis = isStart ? trimEndMillis : value;
            hasTimeSelection = selectionEndMillis > selectionStartMillis;
            return;
        }
        if (isStart)
            selectionStartMillis = Math.min(value, selectionEndMillis - 1);
        else
            selectionEndMillis = Math.max(value, selectionStartMillis + 1);
    }

    onSourceDurationMillisChanged: fitAll()
    onSourceContextChanged: finishTrim(false)
    onTrimStartMillisChanged: { finishTrim(false); Qt.callLater(constrainSelection); }
    onTrimEndMillisChanged: { finishTrim(false); Qt.callLater(constrainSelection); }
    onShownTrimStartChanged: envelopeCanvas.requestPaint()
    onShownTrimEndChanged: envelopeCanvas.requestPaint()
    onShownFadeInChanged: envelopeCanvas.requestPaint()
    onShownFadeOutChanged: envelopeCanvas.requestPaint()
    onFadeInCurveChanged: envelopeCanvas.requestPaint()
    onFadeOutCurveChanged: envelopeCanvas.requestPaint()
    onGainCentibelsChanged: envelopeCanvas.requestPaint()
    onViewStartMillisChanged: envelopeCanvas.requestPaint()
    onViewDurationMillisChanged: envelopeCanvas.requestPaint()
    onTimeAxisStartChanged: envelopeCanvas.requestPaint()
    onTimeAxisWidthChanged: envelopeCanvas.requestPaint()
    onEnvelopeInkChanged: envelopeCanvas.requestPaint()
    onPlaybackPositionMillisChanged: {
        if (!isPlaying || !followPlayhead || zoomFactor <= 1 || activeGesture === "trim") {
            return;
        }
        if (playbackPositionMillis >= viewEndMillis) {
            setViewStart(playbackPositionMillis - viewDurationMillis * 0.12, false);
        } else if (playbackPositionMillis < viewStartMillis) {
            setViewStart(playbackPositionMillis, false);
        }
    }

    Keys.onPressed: function (event) {
        const noModifiers = event.modifiers === Qt.NoModifier;
        if (event.key === Qt.Key_Space && noModifiers) {
            timeline.playPauseRequested();
            event.accepted = true;
        } else if (event.key === Qt.Key_I && noModifiers) {
            timeline.setSelectionBoundary(timeline.playbackPositionMillis, true);
            event.accepted = true;
        } else if (event.key === Qt.Key_O && noModifiers) {
            timeline.setSelectionBoundary(timeline.playbackPositionMillis, false);
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape) {
            if (timeline.activeGesture === "trim")
                timeline.finishTrim(false);
            else
                timeline.clearTimeSelection();
            event.accepted = true;
        } else if (event.key === Qt.Key_Z && (event.modifiers & (Qt.MetaModifier | Qt.ControlModifier))) {
            if (event.modifiers & Qt.ShiftModifier)
                timeline.redoRequested();
            else
                timeline.undoRequested();
            event.accepted = true;
        } else if (event.key === Qt.Key_S && noModifiers) {
            event.accepted = timeline.runSourceEditCommand("split");
        } else if ((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && noModifiers) {
            event.accepted = timeline.runSourceEditCommand("hide");
        } else if (event.key === Qt.Key_M && noModifiers) {
            event.accepted = timeline.runSourceEditCommand("mute");
        } else if (event.key === Qt.Key_R && noModifiers) {
            event.accepted = timeline.runSourceEditCommand("restore");
        }
    }

    component TrimHandle: Item {
        id: handle
        required property bool isStart
        property real pinnedX: 0
        readonly property bool captured: timeline.activeGesture === "trim" && timeline.previewTrimIn === isStart
        readonly property real shownX: timeline.timeToX(isStart ? timeline.shownTrimStart : timeline.shownTrimEnd) - width / 2

        z: 7
        x: captured ? pinnedX : shownX
        width: 12
        height: trackSurface.height
        visible: captured || (x + width >= 0 && x <= trackSurface.width)

        Rectangle {
            objectName: handle.isStart ? "sourceTrimInHandle" : "sourceTrimOutHandle"
            x: handle.shownX - handle.x
            width: handle.width
            height: handle.height
            readonly property bool highlighted: pointer.containsMouse || handle.captured
            color: highlighted ? Theme.accentSurface : Theme.transparent
            border.color: highlighted ? Theme.accent : Theme.transparent

            Rectangle {
                anchors.centerIn: parent
                width: 4
                height: 34
                radius: 2
                color: parent.highlighted ? Theme.accent : Theme.textMuted
            }
        }

        MouseArea {
            id: pointer
            anchors.fill: parent
            enabled: timeline.enabled && timeline.trimEndMillis > timeline.trimStartMillis
            hoverEnabled: true
            cursorShape: Qt.SizeHorCursor
            property real grabOffset: 0

            function preview(mouseX: real): void {
                if (timeline.timeAxisWidth <= 0)
                    return;
                const edgeX = handle.pinnedX + mouseX - grabOffset;
                const millis = timeline.viewStartMillis
                    + (edgeX - timeline.timeAxisStart) / timeline.timeAxisWidth * timeline.viewDurationMillis;
                const minimum = Math.min(timeline.minimumSelectionMillis, timeline.trimEndMillis - timeline.trimStartMillis);
                const lower = handle.isStart ? 0 : timeline.trimStartMillis + minimum;
                const upper = handle.isStart ? timeline.trimEndMillis - minimum : timeline.sourceDurationMillis;
                timeline.trimPreviewMillis = Math.round(timeline.clamp(millis, lower, upper));
                timeline.gestureReadout = timeline.formatTime(timeline.trimPreviewMillis, true);
            }

            onPressed: function (mouse) {
                // Keep input geometry fixed and move only the grip and the trim overlay.
                handle.pinnedX = handle.x;
                grabOffset = mouse.x - handle.width / 2;
                timeline.previewTrimIn = handle.isStart;
                timeline.trimPreviewMillis = handle.isStart ? timeline.trimStartMillis : timeline.trimEndMillis;
                timeline.gestureReadout = timeline.formatTime(timeline.trimPreviewMillis, true);
                timeline.activeGesture = "trim";
                timeline.forceActiveFocus();
            }
            onPositionChanged: function (mouse) {
                if (pressed && handle.captured)
                    preview(mouse.x);
            }
            onReleased: function (mouse) {
                if (handle.captured) {
                    preview(mouse.x);
                    timeline.finishTrim(true);
                }
            }
            onCanceled: if (handle.captured) timeline.finishTrim(false)
        }
    }

    ColumnLayout {
        id: timelineLayout
        anchors.fill: parent
        spacing: 0

        RowLayout {
            id: viewportTools
            objectName: "waveTimelineTools"
            parent: timeline.toolsHost || timelineLayout
            enabled: timeline.enabled
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.editorStripHeight
            Layout.leftMargin: timeline.toolsHost ? 0 : Theme.spaceMd
            Layout.rightMargin: timeline.toolsHost ? 0 : Theme.spaceMd
            spacing: timeline.toolsHost ? 3 : 5

            Text {
                visible: !timeline.toolsHost
                text: qsTr("Timeline")
                color: Theme.textPrimary
                font.pixelSize: Theme.fontBody
                font.bold: true
            }

            Text {
                visible: !timeline.toolsHost
                text: timeline.formatTime(timeline.viewStartMillis, true) + " — " + timeline.formatTime(timeline.viewEndMillis, true)
                color: Theme.textSecondary
                font.pixelSize: Theme.fontMeta
                font.family: "Menlo"
            }

            Item {
                Layout.fillWidth: true
            }

            EchoIconButton {
                objectName: "exactTimeRangeButton"
                source: "qrc:/EchoDesktop/icons/clock.svg"
                toolTipText: qsTr("Select exact time range")
                enabled: timeline.trimEndMillis > timeline.trimStartMillis
                onClicked: timeline.presentExactRange()
            }
            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/follow-playhead.svg"
                toolTipText: qsTr("Follow")
                accessibleName: toolTipText
                checkable: true
                checked: timeline.followPlayhead
                onClicked: timeline.followPlayhead = !timeline.followPlayhead
            }

            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/loop.svg"
                toolTipText: qsTr("Loop")
                accessibleName: toolTipText
                checkable: true
                enabled: timeline.hasTimeSelection
                checked: timeline.loopSelection
                onClicked: timeline.loopSelection = !timeline.loopSelection
            }

            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                toolTipText: qsTr("Clear selection")
                accessibleName: toolTipText
                visible: timeline.hasTimeSelection
                onClicked: timeline.clearTimeSelection()
            }

            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/fit-selection.svg"
                toolTipText: qsTr("Fit selection")
                accessibleName: toolTipText
                enabled: timeline.trimEndMillis > timeline.trimStartMillis
                onClicked: timeline.fitSelection()
            }

            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/fit-all.svg"
                toolTipText: qsTr("Fit all")
                accessibleName: toolTipText
                onClicked: timeline.fitAll()
            }

            Slider {
                id: zoomSlider

                Layout.preferredWidth: timeline.toolsHost ? 76 : 104
                Layout.preferredHeight: 24
                from: 0
                to: Math.log(Math.max(1, timeline.maximumZoomFactor)) / Math.LN2
                value: Math.log(Math.max(1, timeline.zoomFactor)) / Math.LN2
                enabled: timeline.maximumZoomFactor > 1
                Accessible.name: qsTr("Timeline zoom")
                onMoved: timeline.setZoomAround(trackSurface.width / 2, Math.pow(2, value), true)

                background: Rectangle {
                    x: zoomSlider.leftPadding
                    y: Math.round((zoomSlider.height - height) / 2)
                    width: zoomSlider.availableWidth
                    height: 3
                    radius: 2
                    color: zoomSlider.enabled ? Theme.track : Theme.border
                }

                handle: Rectangle {
                    x: zoomSlider.leftPadding + zoomSlider.visualPosition * (zoomSlider.availableWidth - width)
                    y: Math.round((zoomSlider.height - height) / 2)
                    implicitWidth: zoomSlider.pressed ? 13 : 11
                    implicitHeight: zoomSlider.pressed ? 13 : 11
                    radius: width / 2
                    color: zoomSlider.enabled ? Theme.panelRaised : Theme.controlQuiet
                    border.width: 1
                    border.color: zoomSlider.enabled ? Theme.accent : Theme.textDisabled

                    Behavior on implicitWidth {
                        NumberAnimation {
                            duration: 80
                        }
                    }
                    Behavior on implicitHeight {
                        NumberAnimation {
                            duration: 80
                        }
                    }
                }
            }

            Text {
                text: Math.round(timeline.zoomFactor * 10) / 10 + "×"
                color: Theme.textPrimary
                font.pixelSize: Theme.fontMeta
                Layout.preferredWidth: timeline.toolsHost ? 28 : 42
                horizontalAlignment: Text.AlignRight
            }
        }

        Rectangle {
            id: ruler

            Layout.fillWidth: true
            Layout.preferredHeight: 23
            color: Theme.panelInset
            clip: true

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: Theme.border
            }

            Repeater {
                model: timeline.tickCount

                delegate: Item {
                    required property int index

                    property int tickMillis: timeline.firstTickMillis + index * timeline.tickIntervalMillis
                    x: timeline.timeToX(tickMillis)
                    width: 1
                    height: ruler.height
                    visible: tickMillis >= timeline.viewStartMillis && tickMillis <= timeline.viewEndMillis

                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: 1
                        height: 8
                        color: Theme.separatorStrong
                    }

                    Text {
                        x: parent.x + 5 + implicitWidth <= ruler.width - Theme.spaceXs
                            ? 5 : -implicitWidth - 5
                        y: 4
                        text: timeline.formatTime(parent.tickMillis, timeline.tickIntervalMillis < 1000)
                        color: Theme.textSecondary
                        font.pixelSize: 9
                        font.family: "Menlo"
                    }
                }
            }
        }

        Rectangle {
            id: trackSurface
            objectName: "sourceEditTrackSurface"

            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 96
            color: Theme.waveformSurface
            clip: true

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: timeline.timeAxisStart
                anchors.rightMargin: timeline.timeAxisRightInset
                y: timeline.gainToY(0)
                height: 1
                color: Theme.borderStrong
                opacity: 0.7
            }

            Text {
                anchors.right: parent.right
                anchors.rightMargin: timeline.timeAxisRightInset + 4
                y: timeline.gainToY(0) - height - 3
                text: "0 dB"
                color: Theme.textDisabled
                font.pixelSize: 9
            }

            Item {
                id: waveformDisplay
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: timeline.timeAxisStart
                anchors.rightMargin: timeline.timeAxisRightInset
                anchors.verticalCenter: parent.verticalCenter
                height: Math.max(64, parent.height - 28)
                opacity: 0.92

                AssemblyClipWaveform {
                    id: sourceWaveform
                    anchors.fill: parent
                    sourceData: timeline.waveformData
                    viewStartRatio: timeline.viewStartRatio
                    viewEndRatio: timeline.viewEndRatio
                    sourceDurationMillis: timeline.sourceDurationMillis
                    normalize: false
                    fillColor: Theme.waveformFill
                    centerLineColor: Theme.waveformCenter
                }

                Text {
                    anchors.centerIn: parent
                    visible: timeline.waveformPreparing
                    text: qsTr("Preparing waveform…")
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMeta
                }

                // The playhead changes only this clip rectangle. The signal geometry
                // is rebuilt when the viewport or waveform data changes.
                Item {
                    width: waveformDisplay.width * timeline.clamp(
                        (timeline.playbackPositionMillis - timeline.viewStartMillis) / Math.max(1, timeline.viewDurationMillis), 0, 1)
                    height: waveformDisplay.height
                    clip: true
                    visible: width > 0

                    AssemblyClipWaveform {
                        width: waveformDisplay.width
                        height: waveformDisplay.height
                        sourceData: timeline.waveformData
                        viewStartRatio: sourceWaveform.viewStartRatio
                        viewEndRatio: sourceWaveform.viewEndRatio
                        sourceDurationMillis: sourceWaveform.sourceDurationMillis
                        normalize: false
                        fillColor: Theme.waveformPlayed
                        centerLineColor: Theme.transparent
                    }
                }
            }

            SourceEditTimeline {
                x: timeline.timeAxisStart
                width: timeline.timeAxisWidth
                height: parent.height
                z: 6
                draft: timeline.draft
                timeline: timeline
            }

            MouseArea {
                id: trackInput

                property real pressX: 0
                property int anchorMillis: 0
                property bool draggedSelection: false

                anchors.fill: parent
                anchors.rightMargin: timeline.alignedTimeAxisRightInset < 0 ? 0 : timeline.timeAxisRightInset
                z: 1
                enabled: timeline.enabled
                acceptedButtons: Qt.LeftButton
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPressed: function (mouse) {
                    timeline.forceActiveFocus();
                    pressX = mouse.x;
                    anchorMillis = Math.round(timeline.clamp(timeline.xToTime(mouse.x), timeline.trimStartMillis, timeline.trimEndMillis));
                    draggedSelection = false;
                }
                onPositionChanged: function (mouse) {
                    if (!pressed)
                        return;
                    if (!draggedSelection && Math.abs(mouse.x - pressX) < 4)
                        return;
                    draggedSelection = true;
                    const current = Math.round(timeline.clamp(timeline.xToTime(mouse.x), timeline.trimStartMillis, timeline.trimEndMillis));
                    timeline.selectionStartMillis = Math.min(anchorMillis, current);
                    timeline.selectionEndMillis = Math.max(anchorMillis, current);
                    timeline.hasTimeSelection = timeline.selectionEndMillis > timeline.selectionStartMillis;
                    timeline.followPlayhead = false;
                }
                onReleased: function (mouse) {
                    if (draggedSelection && timeline.hasTimeSelection) {
                        timeline.followPlayhead = false;
                    } else {
                        timeline.clearTimeSelection();
                        timeline.followPlayhead = true;
                        timeline.seekRequested(timeline.xToTime(mouse.x));
                    }
                }
                onWheel: function (wheel) {
                    const horizontal = Math.abs(wheel.pixelDelta.x) > Math.abs(wheel.pixelDelta.y);
                    const scrollModifier = (wheel.modifiers & Qt.ShiftModifier) !== 0;
                    if (horizontal || scrollModifier) {
                        const pixels = horizontal ? wheel.pixelDelta.x : wheel.pixelDelta.y !== 0 ? wheel.pixelDelta.y : wheel.angleDelta.y / 2;
                        timeline.scrollBy(-pixels / Math.max(1, timeline.timeAxisWidth) * timeline.viewDurationMillis, true);
                    } else {
                        const delta = wheel.pixelDelta.y !== 0 ? wheel.pixelDelta.y : wheel.angleDelta.y;
                        timeline.setZoomAround(wheel.x, timeline.zoomFactor * Math.pow(1.0025, delta), true);
                    }
                    wheel.accepted = true;
                }
            }

            Rectangle {
                z: 2
                x: timeline.timeAxisStart
                y: 0
                width: Math.max(0, Math.min(timeline.timeAxisEnd, timeline.timeToX(timeline.shownTrimStart)) - x)
                height: parent.height
                color: Theme.window
                opacity: 0.74
            }

            Rectangle {
                z: 2.5
                x: Math.max(timeline.timeAxisStart, timeline.timeToX(timeline.selectionStartMillis))
                y: 0
                width: Math.max(0, Math.min(timeline.timeAxisEnd, timeline.timeToX(timeline.selectionEndMillis)) - x)
                height: parent.height
                color: Theme.accentSurface
                border.color: Theme.accent
                opacity: 0.42
                visible: timeline.hasTimeSelection && width > 0
            }

            Rectangle {
                z: 2
                x: Math.max(timeline.timeAxisStart, timeline.timeToX(timeline.shownTrimEnd))
                y: 0
                width: Math.max(0, timeline.timeAxisEnd - x)
                height: parent.height
                color: Theme.window
                opacity: 0.74
            }

            Canvas {
                id: envelopeCanvas

                anchors.fill: parent
                z: 3
                antialiasing: true
                renderStrategy: Canvas.Immediate

                onWidthChanged: requestPaint()
                onHeightChanged: requestPaint()
                onPaint: {
                    const context = getContext("2d");
                    context.reset();
                    context.clearRect(0, 0, width, height);
                    if (timeline.sourceDurationMillis <= 0) {
                        return;
                    }

                    const startX = timeline.timeToX(timeline.shownTrimStart);
                    const endX = timeline.timeToX(timeline.shownTrimEnd);
                    const silenceY = height - 18;

                    context.save();
                    context.beginPath();
                    context.rect(timeline.timeAxisStart, 0, timeline.timeAxisWidth, height);
                    context.clip();
                    context.strokeStyle = timeline.envelopeInk;
                    context.lineWidth = timeline.hasAuthoredEnvelope ? 2 : 1;
                    context.beginPath();
                    timeline.appendEnvelopePath(context, true);
                    context.stroke();

                    if (timeline.hasAuthoredEnvelope) {
                        context.fillStyle = Theme.accent;
                        context.globalAlpha = 0.06;
                        context.beginPath();
                        context.moveTo(startX, silenceY);
                        timeline.appendEnvelopePath(context, false);
                        context.lineTo(endX, silenceY);
                        context.closePath();
                        context.fill();
                    }
                    context.restore();
                }
            }

            MouseArea {
                id: gainGesture

                z: 5
                x: Math.max(timeline.timeAxisStart, timeline.timeToX(timeline.shownTrimStart + timeline.shownFadeIn))
                y: timeline.gainToY(timeline.gainCentibels) - 10
                width: Math.max(0, Math.min(timeline.timeAxisEnd, timeline.timeToX(timeline.shownTrimEnd - timeline.shownFadeOut)) - x)
                height: 20
                enabled: timeline.enabled && width > 20
                hoverEnabled: true
                cursorShape: Qt.SizeVerCursor
                onPressed: function (mouse) {
                    timeline.beginGesture("gain", timeline.formatGain(timeline.gainCentibels));
                }
                onPositionChanged: function (mouse) {
                    if (!pressed)
                        return;
                    const point = mapToItem(trackSurface, mouse.x, mouse.y);
                    const gain = timeline.yToGain(point.y);
                    timeline.gainRequested(gain);
                    timeline.gestureReadout = timeline.formatGain(gain);
                }
                onReleased: timeline.endGesture()
                onCanceled: timeline.endGesture()
            }

            TrimHandle {
                isStart: true
            }

            TrimHandle {
                isStart: false
            }

            Rectangle {
                id: fadeInHandle

                z: 8
                x: timeline.timeToX(timeline.shownTrimStart + timeline.shownFadeIn) - width / 2
                y: timeline.gainToY(timeline.gainCentibels) - height / 2
                width: 14
                height: 14
                radius: 7
                color: Theme.panelRaised
                border.width: 2
                border.color: fadeInMouse.containsMouse || fadeInMouse.pressed ? Theme.accent : Theme.textMuted
                visible: x + width >= 0 && x <= trackSurface.width

                MouseArea {
                    id: fadeInMouse
                    anchors.fill: parent
                    anchors.margins: -7
                    enabled: timeline.enabled
                    hoverEnabled: true
                    cursorShape: Qt.SizeHorCursor
                    onPressed: timeline.beginGesture("fade", qsTr("Fade in %1").arg(timeline.formatTime(timeline.fadeInMillis, true)))
                    onPositionChanged: function (mouse) {
                        if (!pressed)
                            return;
                        const point = mapToItem(trackSurface, mouse.x, mouse.y);
                        const maximum = Math.max(0, timeline.trimEndMillis - timeline.trimStartMillis - timeline.fadeOutMillis);
                        const value = Math.round(timeline.clamp(timeline.xToTime(point.x) - timeline.trimStartMillis, 0, maximum) / 50) * 50;
                        timeline.fadeRequested(value, timeline.fadeOutMillis);
                        timeline.gestureReadout = qsTr("Fade in %1").arg(timeline.formatTime(value, true));
                    }
                    onReleased: timeline.endGesture()
                    onCanceled: timeline.endGesture()
                }
            }

            Rectangle {
                id: fadeOutHandle

                z: 8
                x: timeline.timeToX(timeline.shownTrimEnd - timeline.shownFadeOut) - width / 2
                y: timeline.gainToY(timeline.gainCentibels) - height / 2
                width: 14
                height: 14
                radius: 7
                color: Theme.panelRaised
                border.width: 2
                border.color: fadeOutMouse.containsMouse || fadeOutMouse.pressed ? Theme.accent : Theme.textMuted
                visible: x + width >= 0 && x <= trackSurface.width

                MouseArea {
                    id: fadeOutMouse
                    anchors.fill: parent
                    anchors.margins: -7
                    enabled: timeline.enabled
                    hoverEnabled: true
                    cursorShape: Qt.SizeHorCursor
                    onPressed: timeline.beginGesture("fade", qsTr("Fade out %1").arg(timeline.formatTime(timeline.fadeOutMillis, true)))
                    onPositionChanged: function (mouse) {
                        if (!pressed)
                            return;
                        const point = mapToItem(trackSurface, mouse.x, mouse.y);
                        const maximum = Math.max(0, timeline.trimEndMillis - timeline.trimStartMillis - timeline.fadeInMillis);
                        const value = Math.round(timeline.clamp(timeline.trimEndMillis - timeline.xToTime(point.x), 0, maximum) / 50) * 50;
                        timeline.fadeRequested(timeline.fadeInMillis, value);
                        timeline.gestureReadout = qsTr("Fade out %1").arg(timeline.formatTime(value, true));
                    }
                    onReleased: timeline.endGesture()
                    onCanceled: timeline.endGesture()
                }
            }

            Rectangle {
                z: 9
                x: timeline.timeToX(timeline.playbackPositionMillis)
                width: 1
                height: parent.height
                color: Theme.textPrimary
                visible: x >= timeline.timeAxisStart && x <= timeline.timeAxisEnd

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 9
                    height: 7
                    color: Theme.textPrimary
                }
            }

            Rectangle {
                z: 10
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 12
                width: gestureText.implicitWidth + 18
                height: 28
                radius: 6
                color: Theme.chrome
                border.color: Theme.borderStrong
                visible: timeline.activeGesture.length > 0

                Text {
                    id: gestureText
                    anchors.centerIn: parent
                    text: timeline.gestureReadout
                    color: Theme.textPrimary
                    font.pixelSize: Theme.fontMeta
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: timeline.showNavigator ? 34 : 0
            Layout.leftMargin: timeline.timeAxisStart
            Layout.rightMargin: timeline.timeAxisRightInset
            spacing: 10
            visible: timeline.showNavigator

            Text {
                text: timeline.formatTime(timeline.viewStartMillis, true)
                color: Theme.textSecondary
                font.pixelSize: Theme.fontMeta
                Layout.preferredWidth: 54
            }

            Slider {
                id: navigator

                Layout.fillWidth: true
                from: 0
                to: Math.max(1, timeline.maximumViewStartMillis)
                value: timeline.viewStartMillis
                enabled: timeline.zoomFactor > 1
                Accessible.name: qsTr("Timeline position")
                onMoved: timeline.setViewStart(value, true)

                background: Rectangle {
                    x: navigator.leftPadding
                    y: Math.round((navigator.height - height) / 2)
                    width: navigator.availableWidth
                    height: 3
                    radius: 2
                    color: navigator.enabled ? Theme.track : Theme.border
                }

                handle: Rectangle {
                    x: navigator.leftPadding + navigator.visualPosition * (navigator.availableWidth - width)
                    y: Math.round((navigator.height - height) / 2)
                    implicitWidth: navigator.pressed ? 13 : 11
                    implicitHeight: navigator.pressed ? 13 : 11
                    radius: width / 2
                    color: navigator.enabled ? Theme.panelRaised : Theme.controlQuiet
                    border.width: 1
                    border.color: navigator.enabled ? Theme.accent : Theme.textDisabled
                }
            }

            Text {
                text: timeline.formatTime(timeline.viewEndMillis, true)
                color: Theme.textSecondary
                font.pixelSize: Theme.fontMeta
                Layout.preferredWidth: 54
                horizontalAlignment: Text.AlignRight
            }

            Rectangle {
                width: selectionText.implicitWidth + 18
                height: 26
                radius: 6
                color: Theme.surfaceSubtle
                border.color: Theme.border

                Text {
                    id: selectionText
                    anchors.centerIn: parent
                    text: (timeline.hasTimeSelection ? qsTr("Time selection %1") : qsTr("Clip %1")).arg(timeline.formatTime(timeline.hasTimeSelection ? timeline.selectionEndMillis - timeline.selectionStartMillis : timeline.shownTrimDuration, true))
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontMeta
                }
            }
        }
    }
}
