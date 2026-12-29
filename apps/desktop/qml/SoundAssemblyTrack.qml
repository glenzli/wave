//! One arrangement lane and its fixed, compact track controls.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "SoundAssemblyEditing.js" as Editing

Rectangle {
    id: trackRow
    required property var track
    required property int trackIndex
    required property real pixelsPerSecond
    required property real playheadMillis
    property var selectedClipIds: [selectedClipId]
    property string groupMoveId: ""
    property real groupMoveDelta: 0
    signal movePreviewRequested(string clipId, real delta)
    required property string selectedClipId
    required property bool canDeleteTrack
    property real timelineWidth: 1200
    property real headerWidth: 208
    property real horizontalOffset: 0
    property real viewportWidth: 1200
    property bool laneInViewport: true
    property var sourceAssets: []
    required property var sourceSpansForClip
    property var waveforms: ({})
    property var snapPosition
    property bool anySolo: false
    property bool trackSelected: false
    property bool automationEditing: false
    property var meterPeaks: ({})
    property point clipWindow: Qt.point(0, -1)
    readonly property string clipOrder: track.clips.map(clip => clip.id).join(",")
    readonly property color trackColor: Theme.assemblyTrackColors[Math.max(0, trackIndex) % 8]
    readonly property var crossfades: Editing.crossfadeOverlays(track.clips)
    readonly property real laneViewportWidth: Math.max(0, viewportWidth - headerWidth)
    signal sourceDropped(var asset, int trackIndex, real positionMillis)
    signal clipEditRequested(int trackIndex, string clipId)
    signal trackValueRequested(int trackIndex, string key, var value)
    signal trackPreviewRequested(int trackIndex, string key, var value)
    signal trackMixResetRequested(int trackIndex)
    signal trackMixerRequested(int trackIndex)
    signal volumeAutomationRequested()
    signal trackDeleteRequested(int trackIndex)
    signal clipSelected(int trackIndex, string clipId, int modifiers, bool preserve)
    signal clipPatchRequested(string clipId, var patch, string kind)
    signal contextRequested
    signal guideChanged(real position)
    signal seekRequested(real position)

    implicitHeight: 130
    color: trackIndex % 2 === 0 ? Theme.panel : Theme.panelInset
    border.width: 1
    border.color: Theme.border

    function assetFor(clip: var): var {
        return sourceAssets.find(source => source.id === clip.assetId) || ({});
    }

    function timeAtLaneX(x: real): real {
        return Math.max(0, (x - Theme.timelineEndPadding) * 1000 / pixelsPerSecond);
    }

    function updateClipWindow(): void {
        const start = horizontalOffset - Theme.timelineEndPadding;
        const toMillis = 1000 / pixelsPerSecond;
        clipWindow = laneInViewport && pixelsPerSecond > 0
            ? Qt.point((start - 160) * toMillis, (start + laneViewportWidth + 160) * toMillis)
            : Qt.point(0, -1);
    }

    function updateClipWindowForGesture(): void {
        // Batch the large number of admission bindings on dense lanes. Sparse
        // lanes can update in place as they scroll in and out vertically.
        if (track.clips.length > 128)
            Qt.callLater(updateClipWindow);
        else
            updateClipWindow();
    }

    onHorizontalOffsetChanged: updateClipWindowForGesture()
    onLaneViewportWidthChanged: updateClipWindowForGesture()
    onLaneInViewportChanged: updateClipWindow()
    onPixelsPerSecondChanged: updateClipWindowForGesture()
    Component.onCompleted: updateClipWindow()

    Item {
        id: lane
        x: trackRow.headerWidth
        width: parent.width - x
        height: parent.height
        clip: true
        TapHandler {
            onTapped: eventPoint => trackRow.seekRequested(trackRow.timeAtLaneX(eventPoint.position.x))
        }
        DropArea {
            anchors.fill: parent
            keys: ["echo-sound"]
            onDropped: drop => {
                if (drop.source && drop.source.asset) {
                    trackRow.sourceDropped(drop.source.asset, trackRow.trackIndex, trackRow.timeAtLaneX(drop.x));
                    drop.acceptProposedAction();
                }
            }
        }
        Repeater {
            model: trackRow.clipOrder ? trackRow.clipOrder.split(",") : []
            delegate: Loader {
                id: clipLoader
                required property string modelData
                required property int index
                readonly property var clip: trackRow.track.clips[index]?.id === modelData ? trackRow.track.clips[index] : null
                readonly property bool selected: trackRow.selectedClipIds.includes(modelData)
                readonly property real moveOffset: selected && trackRow.groupMoveId && trackRow.groupMoveId !== modelData
                    ? trackRow.groupMoveDelta : 0
                readonly property real start: clip ? clip.timelineStartMillis + moveOffset : 0
                readonly property real end: clip ? start + Editing.duration(clip) : 0
                property bool activeGesture: false
                // Keep the active drag alive if it leaves the window. Nearby clips load
                // before they are needed as the viewport scrolls.
                active: !!clip && (activeGesture || (trackRow.clipWindow.x <= trackRow.clipWindow.y
                    && end >= trackRow.clipWindow.x && start <= trackRow.clipWindow.y))
                z: activeGesture ? 5 : selected ? 3 : 1
                anchors.fill: lane
                sourceComponent: Item {
                    SoundAssemblyClip {
                        clipData: clipLoader.clip || ({id: clipLoader.modelData, sourceStartMillis: 0, sourceEndMillis: 0, timelineStartMillis: 0})
                        sourceAsset: trackRow.assetFor(clipData)
                        automationEditing: trackRow.automationEditing
                        title: SoundSemantics.sourceTitle(sourceAsset) || qsTr("Unavailable source")
                        sourceSpans: clipLoader.clip
                            ? trackRow.sourceSpansForClip(clipData, Number(sourceAsset.durationMillis || 0)) : []
                        sourceDuration: sourceSpans.length ? sourceSpans[sourceSpans.length - 1].end : clipData.sourceEndMillis
                        originalDuration: Number(sourceAsset.durationMillis || sourceDuration)
                        waveformLevels: trackRow.waveforms[clipData.assetId] || []
                        pixelsPerSecond: trackRow.pixelsPerSecond
                        timelineInset: Theme.timelineEndPadding
                        selected: clipLoader.selected
                        groupMoveOffset: clipLoader.moveOffset
                        onGestureActiveChanged: clipLoader.activeGesture = gestureActive
                        onMovePreviewRequested: delta => trackRow.movePreviewRequested(delta === 0 ? "" : clipData.id, delta)
                        trackColor: trackRow.trackColor
                        snapPosition: trackRow.snapPosition
                        viewportStart: trackRow.horizontalOffset
                        viewportWidth: trackRow.laneViewportWidth
                        opacity: clipData.muted || trackRow.track.muted || (trackRow.anySolo && !trackRow.track.solo) ? 0.38 : 1
                        onSelectedRequested: (modifiers, preserve) => trackRow.clipSelected(trackRow.trackIndex, clipData.id, modifiers, preserve)
                        onEditRequested: trackRow.clipEditRequested(trackRow.trackIndex, clipData.id)
                        onPatchRequested: (patch, kind) => {
                            if (clipLoader.clip) trackRow.clipPatchRequested(clipLoader.modelData, patch, kind);
                        }
                        onContextRequested: trackRow.contextRequested()
                        onGuideChanged: position => trackRow.guideChanged(position)
                    }
                }
            }
        }
        Canvas {
            id: fadeOverlay
            x: trackRow.horizontalOffset
            y: 43
            width: trackRow.laneViewportWidth
            height: 48
            z: 6
            visible: trackRow.laneInViewport && width > 0 && trackRow.crossfades.length > 0
            onWidthChanged: requestPaint()
            onXChanged: requestPaint()
            onVisibleChanged: if (visible) requestPaint()
            Connections {
                target: trackRow
                function onCrossfadesChanged(): void { fadeOverlay.requestPaint(); }
                function onPixelsPerSecondChanged(): void { fadeOverlay.requestPaint(); }
                function onTrackColorChanged(): void { fadeOverlay.requestPaint(); }
            }
            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                ctx.clearRect(0, 0, width, height);
                ctx.fillStyle = Qt.alpha(trackRow.trackColor, 0.09);
                ctx.strokeStyle = trackRow.trackColor;
                ctx.lineWidth = 1.4;
                const scale = trackRow.pixelsPerSecond / 1000;
                for (const curves of trackRow.crossfades) {
                    const start = Theme.timelineEndPadding + curves.start * scale - x;
                    const span = curves.duration * scale;
                    const left = Math.max(0, start);
                    const right = Math.min(width, start + span);
                    if (right <= left) continue;
                    ctx.fillRect(left, 0, right - left, height);
                    for (const incoming of [false, true]) {
                        ctx.beginPath();
                        for (let pixel = left; pixel <= right; pixel += 2) {
                            const t = (pixel - start) / span;
                            const value = Editing.fadeValue(incoming ? t : 1 - t, incoming ? curves.incoming : curves.outgoing);
                            if (pixel === left)
                                ctx.moveTo(pixel, (1 - value) * height);
                            else
                                ctx.lineTo(pixel, (1 - value) * height);
                        }
                        ctx.stroke();
                    }
                }
            }
        }
    }

    // Counter-scroll the header while retaining the same vertical track geometry.
    Rectangle {
        objectName: "assemblyTrackHeader_" + trackRow.trackIndex
        x: trackRow.horizontalOffset
        width: trackRow.headerWidth
        height: parent.height
        color: trackRow.trackSelected ? Theme.accentSurface : Theme.panelRaised
        z: 10
        Rectangle {
            width: 3
            height: parent.height
            color: trackRow.trackColor
        }
        Rectangle {
            anchors.right: parent.right
            width: 1
            height: parent.height
            color: Theme.borderStrong
        }
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPressed: mouse => mouse.accepted = true
        }
        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 7
            RowLayout {
                spacing: 6
                Text {
                    text: String(trackRow.trackIndex + 1).padStart(2, "0")
                    color: trackRow.trackColor
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                }
                EchoTextField {
                    id: trackTitle
                    Layout.fillWidth: true
                    Layout.preferredHeight: 24
                    text: trackRow.track.name
                    maximumLength: 80
                    padding: 3
                    font.pixelSize: Theme.fontReading
                    font.weight: Font.DemiBold
                    background: Rectangle {
                        color: trackTitle.activeFocus ? Theme.panelRaised : Theme.transparent
                        border.width: trackTitle.activeFocus ? 1 : 0
                        border.color: Theme.focusRing
                        radius: Theme.compactControlRadius
                    }
                    onEditingFinished: {
                        if (text.trim().length > 0 && text.trim() !== trackRow.track.name)
                            trackRow.trackValueRequested(trackRow.trackIndex, "name", text.trim());
                        else
                            text = trackRow.track.name;
                    }
                }
                EchoIconButton {
                    buttonSize: 22
                    iconSize: 14
                    source: "qrc:/EchoDesktop/icons/more-horizontal.svg"
                    toolTipText: qsTr("Track actions")
                    onClicked: trackMenu.popup()
                }
            }
            RowLayout {
                spacing: 5
                Repeater {
                    model: [
                        {
                            key: "muted",
                            label: qsTr("M"),
                            hint: qsTr("Mute track")
                        },
                        {
                            key: "solo",
                            label: qsTr("S"),
                            hint: qsTr("Solo track")
                        }
                    ]
                    delegate: Button {
                        required property var modelData
                        implicitWidth: 27
                        implicitHeight: 24
                        text: modelData.label
                        checkable: true
                        checked: trackRow.track[modelData.key]
                        onClicked: trackRow.trackValueRequested(trackRow.trackIndex, modelData.key, checked)
                        background: Rectangle {
                            radius: 4
                            color: parent.checked ? Qt.alpha(trackRow.trackColor, 0.24) : Theme.controlQuiet
                            border.width: 1
                            border.color: parent.checked ? trackRow.trackColor : Theme.border
                        }
                        contentItem: Text {
                            text: parent.text
                            color: Theme.textPrimary
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                        }
                        ToolTip.visible: hovered
                        ToolTip.text: modelData.hint
                        Accessible.name: modelData.hint
                    }
                }
                EchoStereoMeter {
                    Layout.fillWidth: true
                    leftDb: trackRow.meterPeaks.left ?? -70
                    rightDb: trackRow.meterPeaks.right ?? -70
                }
            }
            EchoParameterSlider {
                objectName: "trackGain"
                Layout.fillWidth: true
                Layout.preferredHeight: 22
                label: qsTr("Gain")
                labelWidth: 26
                valueWidth: 60
                from: -2400
                to: 1200
                stepSize: 50
                value: trackRow.track.gainCentibels
                valueText: (value / 100).toFixed(1) + " dB"
                showNeutralMarker: true
                neutralValue: 0
                property bool dragging: false
                onGestureStarted: dragging = true
                onGestureFinished: {
                    dragging = false;
                    trackRow.trackValueRequested(trackRow.trackIndex, "gainCentibels", Math.round(value));
                }
                onEdited: value => {
                    if (dragging)
                        trackRow.trackPreviewRequested(trackRow.trackIndex, "gainCentibels", Math.round(value));
                    else
                        trackRow.trackValueRequested(trackRow.trackIndex, "gainCentibels", Math.round(value));
                }
                accessibleName: qsTr("Track gain")
            }
            EchoParameterSlider {
                objectName: "trackPan"
                Layout.fillWidth: true
                Layout.preferredHeight: 22
                label: qsTr("Pan")
                labelWidth: 26
                valueWidth: 60
                from: -100
                to: 100
                stepSize: 1
                value: trackRow.track.panPercent
                valueText: value === 0 ? qsTr("Center") : (value < 0 ? "L " : "R ") + Math.abs(value)
                showNeutralMarker: true
                neutralValue: 0
                property bool dragging: false
                onGestureStarted: dragging = true
                onGestureFinished: {
                    dragging = false;
                    trackRow.trackValueRequested(trackRow.trackIndex, "panPercent", Math.round(value));
                }
                onEdited: value => {
                    if (dragging)
                        trackRow.trackPreviewRequested(trackRow.trackIndex, "panPercent", Math.round(value));
                    else
                        trackRow.trackValueRequested(trackRow.trackIndex, "panPercent", Math.round(value));
                }
                accessibleName: qsTr("Track pan")
            }
        }
        Menu {
            id: trackMenu
            MenuItem {
                text: qsTr("Open track mixer")
                onTriggered: trackRow.trackMixerRequested(trackRow.trackIndex)
            }
            MenuItem {
                text: qsTr("Volume automation")
                onTriggered: trackRow.volumeAutomationRequested()
            }
            MenuItem {
                text: qsTr("Reset track mix")
                onTriggered: {
                    trackRow.trackMixResetRequested(trackRow.trackIndex);
                }
            }
            MenuItem {
                text: qsTr("Delete track")
                enabled: trackRow.canDeleteTrack
                onTriggered: trackRow.trackDeleteRequested(trackRow.trackIndex)
            }
        }
    }
}
