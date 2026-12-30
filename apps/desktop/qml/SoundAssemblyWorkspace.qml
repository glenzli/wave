//! Library-driven multi-asset arrangement workspace. It owns composition-time
//! editing while every clip remains pinned to one immutable asset revision.

import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import EchoDesktop
import "SoundAssemblyEditing.js" as Editing
import "SoundAssemblySelection.js" as Selection
import "WaveRoughCut.js" as RoughCut

Rectangle {
    id: workspace

    required property var deliveryController
    readonly property bool processing: soundAssemblyController.running
    readonly property bool delivering: deliveryController.running
    readonly property bool canExport: hasDocument && !processing && !delivering
    readonly property real operationProgress: delivering ? deliveryController.progress : soundAssemblyController.progress
    readonly property bool independentMode: backend.independentEditing === true
    property var document: ({})
    property var assemblies: []
    property var libraryAssets: []
    property bool volumeAutomationVisible: false
    property string volumeAutomationStripId: ""
    property bool volumeAutomationIsBus: false
    property string selectedClipId: ""
    property var selectedClipIds: []
    property var clipClipboard: null
    property string clipboardAssemblyId: ""
    readonly property bool canPasteClips: !!clipClipboard && hasDocument && clipboardAssemblyId === document.id
    property string groupMoveId: ""
    property real groupMoveDelta: 0
    onSelectedClipIdChanged: {
        if (!selectedClipIds.includes(selectedClipId)) selectedClipIds = selectedClipId ? [selectedClipId] : [];
    }
    onDocumentChanged: { groupMoveId = ""; groupMoveDelta = 0; }
    readonly property var selectionBounds: Selection.bounds(tracks, selectedClipIds)
    property var timeSelection: null
    property var reviewSourceRange: null
    property bool musicReviewVisible: false
    readonly property var selectedTimeRange: selectedTimeRangeFor(document, durationMillis)
    readonly property var editingRange: selectedTimeRange || selectionBounds
    readonly property var timelineEditSelection: {
        const range = timeSelection || markerRange(document, selectedMarkerId);
        if (!range && selectionCount !== 1)
            return null;
        let target = null;
        for (const track of tracks) {
            for (const clip of track.clips) {
                if (!selectedClipIds.includes(clip.id))
                    continue;
                const start = clip.timelineStartMillis;
                const end = Editing.end(clip);
                if (range && (range.end <= start || range.start >= end))
                    continue;
                if (target || (range && (range.start < start || range.end > end)))
                    return null;
                target = {clip_id: clip.id, track_id: track.id, asset_id: clip.assetId,
                    start_ms: range ? range.start : start, end_ms: range ? range.end : end};
            }
        }
        return target;
    }
    readonly property int selectionCount: selectedClipIds.length
    property int selectedTrackIndex: -1
    property bool fitPending: false
    property real pixelsPerSecond: 90
    readonly property real trackHeaderWidth: 208
    property real playheadMillis: 0
    property var undoStack: []
    property var redoStack: []
    property bool dirty: false
    property string savedDocumentJson: ""
    property var savedRevisionBase: ({})
    property bool revisionConflict: false
    property alias reloadDialog: reloadConfirmation
    property alias deliveryDialog: exportDialog
    property string errorText: ""
    property bool memorySavedNotice: false
    readonly property string noticeText: memorySavedNotice ? qsTr("This version is now in your memory library.")
        : deliveryController.exportCancelled ? qsTr("Export cancelled.")
        : deliveryController.hasResult && deliveryController.stemCount > 0
            ? qsTr("Exported %1 audio files to %2").arg(deliveryController.stemCount).arg(deliveryController.outputPath) : ""
    property bool sourcesVisible: false
    property bool inspectorVisible: true
    property bool inspectorSpaceAvailable: true
    property real videoReferenceHeight: 0
    readonly property alias videoReferenceHost: videoHost
    property bool waveActionsEnabled: true
    property bool markersVisible: false
    property bool mixerVisible: false
    property string selectedMarkerId: ""
    property string previewMarkerId: ""
    property alias ducking: clipInspector.ducking
    property bool duckingVisible: false
    property bool automationEditing: false
    property bool snapping: true
    property bool followPlayback: true
    property real snapGuideMillis: -1
    property string previewDocumentJson: ""
    property string pendingPreviewJson: ""
    property bool playbackOwned: false
    property bool previewSelection: false
    property bool loopPreview: false
    property alias memoryInfoDialog: memoryInfo
    MemoryInfoDialog { id: memoryInfo; catalogBackend: backend }
    property alias historyDialog: versionHistory
    AssemblyHistoryDialog {
        id: versionHistory
        workspace: workspace; catalogBackend: backend
        renderer: assemblyHistoryController; transport: assemblyHistoryPlayer
        onRestoreRequested: revision => workspace.restoreHistoryRevision(revision)
    }
    readonly property var previewBounds: previewBoundsFor(document)
    readonly property real previewRangeStart: previewBounds.start
    readonly property real previewRangeEnd: previewBounds.end
    onPreviewRangeStartChanged: stopInsertAudition()
    onPreviewRangeEndChanged: stopInsertAudition()
    readonly property string previewKey: authoredJson(document) + "|" + previewRangeStart + ":" + previewRangeEnd
    property bool publishingLiveMix: false
    onPreviewKeyChanged: if (playbackOwned && !publishingLiveMix) stopPlayback()
    property int insertAuditionIndex: -1
    property var insertAuditionPair: null
    readonly property bool insertAuditionActive: !!insertAudition.firstRole
    readonly property string insertAuditionRole: insertAudition.playingRole
    readonly property bool insertAuditionPreparing: insertAudition.preparing || !!insertAudition.switchingRole
    readonly property bool insertAuditionSwitching: insertAuditionActive
        && (!!insertAudition.switchingRole || !insertAudition.playingRole)
    readonly property var mixMeterPlayer: insertAuditionActive ? materialPlayer : playbackOwned ? player : null
    readonly property var trackMeterPeaks: mixMeterPlayer?.playing ? mixMeterPlayer.assemblyTrackPeaks : []
    readonly property int mixLoudnessTarget: mixInspector.loudnessTarget
    readonly property var insertLoudnessMatch: waveProposalMix.auditionLoudness
    readonly property bool canMatchInsertLoudness: insertAuditionActive && !insertAuditionSwitching
        && waveProposalMix.canMatchAuditionLoudness
    readonly property bool insertAuditionFirstIsA: insertAudition.firstRole === "original"
    onMixLoudnessTargetChanged: syncMixLoudness()
    onInsertAuditionActiveChanged: syncMixLoudness()
    function syncMixLoudness(reset = false): void {
        player.monitorAssemblyLoudness(insertAuditionActive ? -2 : mixLoudnessTarget, reset && !insertAuditionActive);
        materialPlayer.monitorAssemblyLoudness(insertAuditionActive ? mixLoudnessTarget : -2, reset && insertAuditionActive);
    }
    function toggleInsertLoudnessMatch(): void {
        const match = insertLoudnessMatch;
        waveProposalMix.clearAuditionLoudness();
        if (!match.measuring && !match.available && canMatchInsertLoudness)
            waveProposalMix.matchAuditionLoudness();
    }
    WaveHandoffMixAudition {
        id: insertAudition
        renderer: waveProposalMix
        transport: materialPlayer
        onFailed: message => workspace.presentError(message)
        onFirstRoleChanged: if (!firstRole) {
            workspace.insertAuditionIndex = -1;
            workspace.insertAuditionPair = null;
        }
        onTimelineMillisChanged: {
            if (playingRole && transport.active && workspace.visible) {
                workspace.playheadMillis = timelineMillis;
                if (workspace.followPlayback)
                    Qt.callLater(workspace.revealPlaybackPosition);
            }
        }
    }
    property real previewStartMillis: 0
    readonly property bool previewCurrent: soundAssemblyController.hasPreview && previewDocumentJson === previewKey
    readonly property bool transportBusy: soundAssemblyController.running && !soundAssemblyController.preparingPlayback
    readonly property bool previewBuffering: playbackOwned && player.playing && player.buffering
    readonly property real scrollPosition: timelineFlick.contentX
    readonly property real laneViewportWidth: Math.max(1, timelineFlick.width - trackHeaderWidth)
    signal editClipRequested(var asset, var revision, string clipId, bool openEffects)
    signal memoryOpened(string assemblyId)
    signal voxDubbingRequested()
    signal rhythmCueRequested()
    signal audioRepairRequested()
    signal clipSpeedRequested()
    signal recordSourceRequested()
    signal inspectorSpaceRequested()
    signal playbackPreparationStage(string step)

    readonly property bool canUndo: undoStack.length > 0
    readonly property bool canRedo: redoStack.length > 0
    readonly property bool hasDocument: document && document.id !== undefined
    readonly property var tracks: hasDocument ? document.tracks : []
    readonly property string timelineTrackOrder: tracks.map(track => track.id).join(",")
    readonly property var emptyTimelineTrack: ({name: "", clips: [], muted: false, solo: false, gainCentibels: 0, panPercent: 0})
    readonly property var buses: hasDocument ? document.buses || [] : []
    readonly property int trackLimit: soundAssemblyController.trackLimit
    readonly property int clipLimit: soundAssemblyController.clipLimit
    readonly property int busLimit: soundAssemblyController.busLimit
    readonly property int insertLimit: soundAssemblyController.insertLimit
    readonly property int volumeAutomationPointLimit: soundAssemblyController.volumeAutomationPointLimit
    readonly property real durationMillis: assemblyDuration(document)
    readonly property var markers: (document.markers || []).slice().sort((a, b) => a.startMillis - b.startMillis || a.id.localeCompare(b.id))
    readonly property real timelineWidth: Math.max(laneViewportWidth, laneXAtTime(durationMillis) + 100)
    readonly property var selectedClip: clipById(selectedClipId)
    readonly property real tickStepSeconds: Editing.gridSeconds(pixelsPerSecond)
    readonly property real tickStepPixels: tickStepSeconds * pixelsPerSecond
    readonly property int firstVisibleTick: Math.max(0, Math.floor((scrollPosition - Theme.timelineEndPadding) / tickStepPixels))

    color: Theme.canvasSurround
    focus: true

    ListModel { id: timelineTrackModel }
    onTimelineTrackOrderChanged: syncTimelineTracks()

    function syncTimelineTracks(): void {
        // Adding or removing cue tracks should leave existing clip delegates mounted.
        const trackIds = timelineTrackOrder ? timelineTrackOrder.split(",") : [];
        const retained = new Set(trackIds);
        for (let row = timelineTrackModel.count - 1; row >= 0; --row) {
            if (!retained.has(timelineTrackModel.get(row).trackId))
                timelineTrackModel.remove(row);
        }
        for (let row = 0; row < trackIds.length; ++row) {
            const trackId = trackIds[row];
            let existing = row;
            while (existing < timelineTrackModel.count && timelineTrackModel.get(existing).trackId !== trackId)
                ++existing;
            if (existing === timelineTrackModel.count)
                timelineTrackModel.insert(row, {trackId: trackId});
            else if (existing !== row)
                timelineTrackModel.move(existing, row, 1);
        }
    }

    function clone(value: var): var {
        return JSON.parse(JSON.stringify(value));
    }

    function copyAssembly(value: var): var {
        const authored = Object.assign({}, value);
        const sources = authored.clipSources;
        delete authored.clipSources;
        const copy = clone(authored);
        // Source pins describe an immutable catalog revision. Editing the
        // timeline must copy its authored fields, but can share these pins.
        if (sources !== undefined)
            copy.clipSources = sources;
        return copy;
    }

    function presentError(message: string): void {
        errorText = message;
        errorTimer.restart();
    }

    function authoredJson(value: var): string {
        if (!value || value.id === undefined)
            return "";
        return JSON.stringify({
            id: value.id,
            name: value.name,
            master: value.master,
            tracks: value.tracks,
            buses: value.buses || [],
            markers: value.markers || []
        });
    }

    function fadeCurveIndex(value: var): int {
        if (value === "smooth")
            return 1;
        if (value === "equal_power")
            return 2;
        return 0;
    }

    function fadeCurveValue(index: int): string {
        return index === 1 ? "smooth" : index === 2 ? "equal_power" : "linear";
    }

    function refreshAssemblies(): void {
        playbackPreparationStage("refreshAssets");
        refreshLibraryAssets();
        playbackPreparationStage("refreshAssemblyList");
        refreshAssemblyList();
        playbackPreparationStage("refreshFinished");
    }

    function refreshLibraryAssets(): void {
        const existing = new Map(libraryAssets.map(asset => [asset.id, asset]));
        libraryAssets = clone(backend.listAssets()).map(asset => {
            const previous = existing.get(asset.id);
            return previous && JSON.stringify(previous) === JSON.stringify(asset) ? previous : asset;
        });
    }

    function refreshAssemblyList(): void {
        assemblies = backend.listSoundAssemblies();
        if (!hasDocument && assemblies.length > 0)
            openAssembly(assemblies[0].assemblyId);
    }

    function loadRevision(revision: var): void {
        if (!revision || revision.error) {
            presentError(revision && revision.error ? revision.error : qsTr("The assembly could not be opened."));
            return;
        }
        stopPlayback();
        previewDocumentJson = "";
        pendingPreviewJson = "";
        timeSelection = null;
        previewSelection = false;
        previewMarkerId = "";
        selectedMarkerId = "";
        rememberRevisionBase(revision);
        if (clipboardAssemblyId !== revision.id) {
            clipClipboard = null;
            clipboardAssemblyId = "";
        }
        document = clone(revision);
        selectedTrackIndex = document.tracks.length > 0 ? 0 : -1;
        selectedClipId = document.tracks.length > 0 && document.tracks[0].clips.length > 0 ? document.tracks[0].clips[0].id : "";
        selectedClipIds = selectedClipId ? [selectedClipId] : [];
        playheadMillis = 0;
        undoStack = [];
        redoStack = [];
        savedDocumentJson = authoredJson(document);
        dirty = false;
        errorText = "";
        refreshAssemblies();
        fitPending = true;
        Qt.callLater(fitProject);
    }

    function openAssembly(assemblyId: string): void {
        commitFocusedInput();
        if (delivering || (dirty && !saveRevision()))
            return;
        soundAssemblyController.cancel();
        materialPlayer.stop();
        loadRevision(backend.soundAssembly(assemblyId));
    }

    function rememberRevisionBase(revision: var): void {
        savedRevisionBase = {revisionId: revision.revisionId, revisionNumber: revision.revisionNumber,
                             createdAtMillis: revision.createdAtMillis};
        revisionConflict = false;
        errorText = "";
    }

    function withSavedRevisionBase(value: var): var {
        const next = copyAssembly(value);
        for (const key of Object.keys(savedRevisionBase)) next[key] = savedRevisionBase[key];
        return next;
    }

    function archiveCurrentAssembly(): void {
        if (!hasDocument || processing || delivering) return;
        if (backend.archiveSoundAssembly(document.id)) {
            stopPlayback();
            document = ({});
            savedDocumentJson = "";
            savedRevisionBase = ({});
            revisionConflict = false;
            errorText = "";
            undoStack = [];
            redoStack = [];
            dirty = false;
            refreshAssemblies();
        } else {
            presentError(qsTr("The assembly could not be archived."));
        }
    }

    function historySnapshot(dynamics = null): var {
        const content = copyAssembly(document);
        for (const key of ["revisionId", "revisionNumber", "createdAtMillis"]) delete content[key];
        return {document: content, selection: timelineSelection(), playhead: playheadMillis, dynamics};
    }

    function timelineSelection(): var {
        return {track: tracks[selectedTrackIndex]?.id || "", clips: selectedClipIds.slice(), primary: selectedClipId,
                marker: selectedMarkerId, range: timeSelection, previewSelection: previewSelection,
                previewMarker: previewMarkerId};
    }

    function restoreTimelineSelection(selection: var): void {
        // A sequence read from a QVariantMap comes from Qt as an array-like object.
        const clips = selection.clips;
        const ids = clips && Number.isInteger(clips.length) && clips.length <= clipLimit
            ? Array.from(new Set(Array.from(clips))) : [];
        const locations = new Map();
        for (let index = 0; index < tracks.length; ++index) {
            for (const clip of tracks[index].clips) locations.set(clip.id, index);
        }
        selectedClipIds = ids.filter(id => locations.has(id));
        selectedClipId = selectedClipIds.includes(selection.primary) ? selection.primary : selectedClipIds[0] || "";
        const trackIndex = selectedClipId ? locations.get(selectedClipId) : tracks.findIndex(track => track.id === selection.track);
        selectedTrackIndex = trackIndex >= 0 ? trackIndex : tracks.length ? 0 : -1;
        selectedMarkerId = markers.some(marker => marker.id === selection.marker) ? selection.marker : "";
        const previewMarker = markerRange(document, selection.previewMarker);
        previewMarkerId = previewMarker && previewMarker.end <= durationMillis ? selection.previewMarker : "";
        const range = selection.range;
        timeSelection = range && Number.isInteger(range.start) && Number.isInteger(range.end)
            && 0 <= range.start && range.start < range.end && range.end <= durationMillis
            ? {start: range.start, end: range.end} : null;
        previewSelection = selection.previewSelection === true;
    }

    function timelineView(): var {
        return {assemblyId: document.id, revisionId: document.revisionId,
                selection: timelineSelection(), playhead: playheadMillis};
    }

    function restoreTimelineView(view: var): void {
        if (view.assemblyId !== document.id || view.revisionId !== document.revisionId || !view.selection)
            return;
        restoreTimelineSelection(view.selection);
        if (Number.isFinite(view.playhead)) seekTo(view.playhead);
    }

    function reloadLatestRevision(): void {
        // Called only after explicit confirmation. A failed read retains the draft.
        if (delivering) return;
        soundAssemblyController.cancel();
        materialPlayer.stop();
        loadRevision(backend.soundAssembly(document.id));
    }

    function pushUndo(dynamics = null): void {
        const next = undoStack.slice();
        next.push(historySnapshot(dynamics));
        if (next.length > 80)
            next.shift();
        undoStack = next;
        redoStack = [];
    }

    function mutate(callback: var): void {
        if (!hasDocument || processing)
            return;
        const next = copyAssembly(document);
        callback(next);
        if (authoredJson(next) === authoredJson(document)) {
            // A drag can return to its starting value after transient audition.
            if (previewCurrent) soundAssemblyController.updatePreviewMix(document, playbackOwned && player.active);
            return;
        }
        pushUndo();
        publishDocument(next);
        dirty = authoredJson(next) !== savedDocumentJson;
        reconcileSelection();
    }

    function publishDocument(next: var, placementChanged = false): void {
        stopInsertAudition();
        const bounds = placementChanged ? null : previewBoundsFor(next);
        const live = !!bounds && previewCurrent && bounds.start === previewRangeStart && bounds.end === previewRangeEnd
                     && soundAssemblyController.updatePreviewMix(next, playbackOwned && player.active);
        if (!live) stopPlayback();
        publishingLiveMix = live;
        document = next;
        if (live) previewDocumentJson = previewKey;
        publishingLiveMix = false;
    }

    function previewTrackValue(trackIndex: int, key: string, value: var): void {
        if (processing || !previewCurrent || !playbackOwned || !player.active) return;
        if (key === "gainCentibels") {
            previewFaderGain(tracks[trackIndex]?.id || "", false, value);
            return;
        }
        const next = copyAssembly(document);
        next.tracks[trackIndex][key] = value;
        soundAssemblyController.updatePreviewMix(next, true);
    }

    function previewFaderGain(stripId: string, bus: bool, value: int): void {
        if (!processing && previewCurrent && playbackOwned && player.active && stripId)
            soundAssemblyController.previewFaderGain(stripId, bus, value);
    }

    function documentWithInsert(value: var, address: var, replacement: var): var {
        const key = address.bus ? "buses" : "tracks";
        const strips = value[key].slice();
        const stripIndex = strips.findIndex(strip => strip.id === address.stripId);
        const strip = strips[stripIndex];
        if (!strip?.inserts?.[address.slot]) return null;
        const inserts = strip.inserts.slice();
        inserts[address.slot] = replacement;
        strips[stripIndex] = Object.assign({}, strip, {inserts});
        return Object.assign({}, value, {[key]: strips});
    }

    function updateDynamicsPreview(address: var, node: var, commit: bool): bool {
        if (insertAuditionActive) {
            const pair = insertAuditionPair;
            if (!pair || insertAuditionSwitching || pair.bus !== address.bus
                || pair.stripId !== address.stripId || pair.slot !== address.slot)
                return false;
            const audible = insertAuditionRole === "candidate" && materialPlayer.active;
            if (!commit && !audible) return false;
            const alternate = insertAudition.firstRole === "original";
            if (!waveProposalMix.editPreviewDynamics(address.stripId, address.bus,
                    address.slot, node, alternate, commit, audible))
                return false;
            if (commit) pair.wet = documentWithInsert(pair.wet, address, node);
            return true;
        }
        if (!previewCurrent || (!commit && !(playbackOwned && player.active)))
            return false;
        return soundAssemblyController.editPreviewDynamics(address.stripId, address.bus,
            address.slot, node, false, commit, playbackOwned && player.active);
    }

    function previewDynamicsInsert(bus: bool, stripId: string, slot: int, node: var): void {
        updateDynamicsPreview({bus, stripId, slot}, node, false);
    }

    function publishDynamicsDocument(next: var, address: var): void {
        const strips = address.bus ? next.buses : next.tracks;
        const node = strips.find(strip => strip.id === address.stripId)?.inserts?.[address.slot];
        if (!node || !updateDynamicsPreview(address, node, true)) {
            publishDocument(next);
            return;
        }
        publishingLiveMix = !insertAuditionActive;
        document = next;
        if (publishingLiveMix) previewDocumentJson = previewKey;
        publishingLiveMix = false;
    }

    function editDynamicsInsert(bus: bool, stripId: string, slot: int, node: var): void {
        if (!hasDocument || processing) return;
        const address = {bus, stripId, slot};
        const next = documentWithInsert(document, address, node);
        if (!next) return;
        if (authoredJson(next) === authoredJson(document)) {
            updateDynamicsPreview(address, node, true);
            return;
        }
        pushUndo(address);
        publishDynamicsDocument(next, address);
        dirty = authoredJson(document) !== savedDocumentJson;
    }

    function markerRange(value: var, id: string): var {
        const marker = (value.markers || []).find(item => item.id === id);
        return marker && marker.endMillis > marker.startMillis
            ? {start: marker.startMillis, end: marker.endMillis} : null;
    }

    function selectedTimeRangeFor(value: var, duration: real): var {
        const range = timeSelection || markerRange(value, selectedMarkerId);
        return range && range.end <= duration ? range : null;
    }

    function selectTimeRange(first: real, last: real): void {
        const start = Editing.clamp(Math.round(Math.min(first, last)), 0, durationMillis);
        const end = Editing.clamp(Math.round(Math.max(first, last)), 0, durationMillis);
        if (!(end > start))
            return;
        selectedMarkerId = "";
        previewMarkerId = "";
        timeSelection = {start: start, end: end};
        previewSelection = true;
        seekTo(start);
    }

    function clearTimeSelection(): void {
        if (!timeSelection)
            return;
        previewSelection = false;
        timeSelection = null;
    }

    function previewBoundsFor(value: var): var {
        const duration = assemblyDuration(value);
        const marker = markerRange(value, previewMarkerId);
        if (marker && marker.end <= duration)
            return marker;
        const selected = previewSelection
            ? (selectedTimeRangeFor(value, duration) || Selection.bounds(value.tracks || [], selectedClipIds)) : null;
        return selected || {start: 0, end: duration};
    }

    function addMarker(useSelection: bool): void {
        if (!hasDocument || processing || markers.length >= 256 || (useSelection && !editingRange)) return;
        const marker = {id: backend.newAssemblyObjectId(), name: (useSelection ? qsTr("Range %1") : qsTr("Marker %1")).arg(markers.length + 1),
                        startMillis: Math.round(useSelection ? editingRange.start : playheadMillis)};
        if (useSelection) marker.endMillis = Math.round(editingRange.end);
        mutate(next => { next.markers = (next.markers || []).concat([marker]); });
        if (useSelection) clearTimeSelection();
        selectedMarkerId = marker.id;
        markersVisible = true;
    }

    function patchMarker(id: string, key: string, value: var): void {
        mutate(next => {
            const marker = (next.markers || []).find(item => item.id === id);
            if (marker) marker[key] = value;
        });
    }

    function deleteMarker(id: string): void {
        mutate(next => next.markers = (next.markers || []).filter(item => item.id !== id));
        if (selectedMarkerId === id) selectedMarkerId = "";
    }

    function seekMarker(id: string): void {
        const marker = markers.find(item => item.id === id);
        if (!marker || marker.startMillis > durationMillis) return;
        clearTimeSelection();
        selectedMarkerId = id;
        seekTo(marker.startMillis);
        timelineFlick.contentX = Math.max(0, Math.min(timelineFlick.contentWidth - timelineFlick.width, laneXAtTime(marker.startMillis) - 40));
    }

    function navigateMarker(direction: int): void {
        const available = markers.filter(item => item.startMillis <= durationMillis);
        const next = direction > 0 ? available.find(item => item.startMillis > playheadMillis + 1)
                                  : available.slice().reverse().find(item => item.startMillis < playheadMillis - 1);
        if (next) seekMarker(next.id);
    }

    function previewMarker(id: string): void {
        const marker = markers.find(item => item.id === id);
        if (!marker || !(marker.endMillis > marker.startMillis) || marker.endMillis > durationMillis) return;
        clearTimeSelection();
        previewSelection = false;
        previewMarkerId = id;
        selectedMarkerId = id;
        playheadMillis = marker.startMillis;
        preview();
    }

    function undo(): void {
        commitFocusedInput();
        if (!canUndo)
            return;
        const previous = undoStack.slice();
        const target = previous.pop();
        const future = redoStack.slice();
        future.push(historySnapshot(target.dynamics));
        undoStack = previous;
        redoStack = future;
        restoreHistorySnapshot(target);
    }

    function redo(): void {
        commitFocusedInput();
        if (!canRedo)
            return;
        const future = redoStack.slice();
        const target = future.pop();
        const previous = undoStack.slice();
        previous.push(historySnapshot(target.dynamics));
        undoStack = previous;
        redoStack = future;
        restoreHistorySnapshot(target);
    }

    function restoreHistorySnapshot(target: var): void {
        // Recover a cursor clamped by a shortening edit without moving a cursor that the user has since repositioned.
        const restorePlayhead = playheadMillis === durationMillis && target.playhead > playheadMillis;
        const next = withSavedRevisionBase(target.document);
        if (target.dynamics) publishDynamicsDocument(next, target.dynamics);
        else publishDocument(next);
        restoreTimelineSelection(target.selection);
        if (restorePlayhead) seekTo(target.playhead);
        dirty = authoredJson(document) !== savedDocumentJson;
    }

    // Complete the focused field before reading dirty state or changing its clip.
    // Toolbar buttons deliberately keep focus; Qt commits editable controls on
    // focus loss, so doing this after selection/save would target stale state.
    function commitFocusedInput(): void {
        forceActiveFocus();
    }

    function saveRevision(): var {
        commitFocusedInput();
        return checkpointRevision();
    }

    // Recovery may checkpoint authored changes while another field is being
    // typed. It must not steal focus or turn each partial number into an edit.
    function checkpointRevision(): var {
        if (!hasDocument)
            return null;
        playbackPreparationStage("serializeDraft");
        const authored = Object.assign({}, document, savedRevisionBase);
        delete authored.clipSources;
        playbackPreparationStage("saveCatalog");
        const saved = backend.saveSoundAssembly(authored);
        if (!saved || saved.error) {
            if (saved && saved.errorCode === "assembly_revision_conflict") revisionConflict = true;
            presentError(saved && saved.error ? saved.error : qsTr("The assembly version could not be saved."));
            return null;
        }
        playbackPreparationStage("copySavedRevision");
        rememberRevisionBase(saved);
        const checkpoint = copyAssembly(saved);
        playbackPreparationStage("publishRevision");
        // A recovery checkpoint keeps the already-auditioned draft's content.
        if (insertAuditionActive) document = checkpoint;
        else publishDocument(checkpoint);
        playbackPreparationStage("updateSavedState");
        savedDocumentJson = authoredJson(document);
        dirty = false;
        // The backend already refreshed the catalog views via soundAssembliesChanged.
        reconcileSelection();
        playbackPreparationStage("checkpointFinished");
        return document;
    }

    function save(): void {
        saveRevision();
    }

    function restoreHistoryRevision(revision: var): void {
        commitFocusedInput();
        if (!hasDocument || !revision || revision.id!==document.id || processing)
            return;
        if (authoredJson(revision)===authoredJson(document)) return;
        pushUndo();
        const next=withSavedRevisionBase(revision);
        publishDocument(next);
        dirty=authoredJson(document)!==savedDocumentJson;
        reconcileSelection();
    }

    function preview(): void {
        commitFocusedInput();
        stopInsertAudition();
        materialPlayer.stop();
        const revision = dirty ? saveRevision() : document;
        if (revision) preparePlayback(revision);
    }

    function preparePlayback(revision: var): void {
        playbackPreparationStage("preparePlayback");
        pendingPreviewJson = previewKey;
        previewStartMillis = playheadMillis < previewRangeStart || playheadMillis >= previewRangeEnd ? previewRangeStart : playheadMillis;
        playbackOwned = true;
        const fullTimeline = previewRangeStart === 0 && previewRangeEnd === durationMillis;
        soundAssemblyController.prepareRangePreview(revision, previewRangeStart, previewRangeEnd,
            fullTimeline ? previewStartMillis : -1);
        playbackPreparationStage("playbackSubmitted");
    }

    function exportMix(range: var): bool {
        if (!canExport) return false;
        commitFocusedInput();
        const revision = dirty ? saveRevision() : document;
        if (!revision)
            return false;
        exportDialog.revision = clone(revision);
        exportDialog.timeRange = range ? clone(range) : null;
        exportDialog.open();
        return true;
    }

    function keepMemory(): void {
        if (processing || delivering) return;
        commitFocusedInput();
        materialPlayer.stop();
        const revision = dirty ? saveRevision() : document;
        if (revision)
            soundAssemblyController.saveToMemory(revision);
    }

    function revealMaterial(assetId: string): void {
        sourcesVisible = true;
        sourceBrowser.revealAsset(assetId);
    }

    function sourceAsset(clip: var): var {
        return clip ? libraryAssets.find(asset => asset.id === clip.assetId) || null : null;
    }
    function sourceName(clip: var): string {
        const asset = sourceAsset(clip);
        return asset ? SoundSemantics.sourceTitle(asset) : qsTr("Unavailable source");
    }
    function openClipEditor(openEffects = false): void {
        commitFocusedInput();
        if (!selectedClip)
            return;
        const clipId = selectedClip.id;
        const revision = dirty ? saveRevision() : document;
        if (!revision)
            return;
        const source = revision.clipSources.find(source => source.clipId === clipId);
        const original = sourceAsset(clipById(clipId));
        if (!source || !original)
            return;
        const asset = clone(original);
        for (const key of Object.keys(source))
            asset[key] = source[key];
        asset.adjustmentRevision = source.adjustmentRevisionId;
        editClipRequested(asset, clone(revision), clipId, openEffects);
    }
    function acceptClipRevision(revision: var): void {
        publishSavedRevision(clone(revision));
        refreshAssemblies();
    }
    function publishSavedRevision(revision: var): void {
        stopInsertAudition();
        pushUndo();
        rememberRevisionBase(revision);
        // This is the caller's private JS snapshot. Existing authored tracks can
        // keep their identities when the saved version added or updated other tracks.
        const existing = new Map(tracks.map(track => [track.id, track]));
        for (let row = 0; row < revision.tracks.length; ++row) {
            const current = existing.get(revision.tracks[row].id);
            if (current && JSON.stringify(current) === JSON.stringify(revision.tracks[row]))
                revision.tracks[row] = current;
        }
        document = revision;
        savedDocumentJson = authoredJson(document);
        dirty = false;
        reconcileSelection();
    }

    function assemblyDuration(value: var): real {
        if (!value || !value.tracks)
            return 0;
        let maximum = 0;
        for (const track of value.tracks) {
            for (const clip of track.clips) {
                maximum = Math.max(maximum, clip.timelineStartMillis + clip.sourceEndMillis - clip.sourceStartMillis);
            }
        }
        return maximum;
    }

    function clipById(clipId: string): var {
        if (!hasDocument || clipId.length === 0)
            return null;
        for (let trackIndex = 0; trackIndex < document.tracks.length; ++trackIndex) {
            for (const clip of document.tracks[trackIndex].clips) {
                if (clip.id === clipId)
                    return clip;
            }
        }
        return null;
    }

    function clipLocation(clipId: string): var {
        if (!hasDocument)
            return null;
        for (let trackIndex = 0; trackIndex < document.tracks.length; ++trackIndex) {
            for (let clipIndex = 0; clipIndex < document.tracks[trackIndex].clips.length; ++clipIndex) {
                if (document.tracks[trackIndex].clips[clipIndex].id === clipId)
                    return ({
                            trackIndex: trackIndex,
                            clipIndex: clipIndex
                        });
            }
        }
        return null;
    }

    function reconcileSelection(): void {
        selectedClipIds = selectedClipIds.filter(id => clipLocation(id) !== null);
        if (!selectedClipIds.includes(selectedClipId)) selectedClipId = selectedClipIds[0] || "";
        let location = clipLocation(selectedClipId);
        if (location === null) {
            for (let index = 0; index < tracks.length; ++index) {
                if (tracks[index].clips.length) { selectedClipId = tracks[index].clips[0].id; location = {trackIndex: index}; break; }
            }
        }
        selectedTrackIndex = location ? location.trackIndex : tracks.length ? 0 : -1;
    }

    function applySelectionResult(result: var): bool {
        if (!hasDocument || processing) return false;
        if (result.error) {
            const messages = {capacity: qsTr("This edit would exceed the %1-clip limit.").arg(clipLimit),
                automationCapacity: qsTr("This edit would exceed the automation point limit."),
                duration: qsTr("This edit would exceed the four-hour timeline."),
                empty: qsTr("Keep at least one clip in the project."),
                split: qsTr("Place the playhead inside a selected clip before splitting."),
                track: qsTr("The selected clips cannot move beyond the first or last track."),
                clipboardTrack: qsTr("A copied clip's original track no longer exists.")};
            if (messages[result.error]) presentError(messages[result.error]);
            return false;
        }
        if (JSON.stringify(result.tracks) === JSON.stringify(tracks)) return false;
        const activeId = selectedClipId;
        mutate(next => {
            next.tracks = result.tracks;
            if (result.buses) next.buses = result.buses;
            if (result.markers) next.markers = result.markers;
        });
        selectedClipIds = result.ids || [];
        selectedClipId = selectedClipIds.includes(activeId) ? activeId : selectedClipIds[0] || "";
        reconcileSelection();
        return true;
    }

    function setTrackValue(trackIndex: int, key: string, value: var): void {
        mutate(next => next.tracks[trackIndex][key] = value);
    }

    function openVolumeAutomation(stripId: string, isBus: bool): void {
        const track = tracks[Math.max(0, selectedTrackIndex)];
        volumeAutomationStripId = stripId || (track ? track.id : "");
        volumeAutomationIsBus = isBus;
        volumeAutomationVisible = true;
    }

    function applyVolumeAutomation(stripId: string, lane: var, isBus: bool): void {
        const index = (isBus ? buses : tracks).findIndex(strip => strip.id === stripId);
        if (!hasDocument || processing || index < 0)
            return;
        const position = playheadMillis;
        const resume = previewCurrent && playbackOwned && player.playing;
        if (resume) stopPlayback();
        mutate(next => {
            const strip = (isBus ? next.buses : next.tracks)[index];
            if (!lane.enabled && !lane.points.length)
                delete strip.volumeAutomation;
            else
                strip.volumeAutomation = lane;
        });
        if (resume) {
            seekTo(position);
            togglePlayback();
        }
    }

    function openTrackMixer(trackIndex: int): void {
        if (trackIndex >= 0 && trackIndex < tracks.length)
            mixInspector.trackId = tracks[trackIndex].id;
        mixInspector.showBuses = false;
        markersVisible = false;
        mixerVisible = true;
        if (!inspectorSpaceAvailable)
            inspectorSpaceRequested();
    }

    function openTrackEffects(trackIndex: int): void {
        if (processing || !tracks[trackIndex])
            return;
        const trackId = tracks[trackIndex].id;
        openTrackMixer(trackIndex);
        Qt.callLater(() => {
            if (mixInspector.visible && mixInspector.stripId === trackId)
                mixInspector.showEffectChain();
        });
    }

    function setTrackOutput(trackIndex: int, busId: string): void {
        mutate(next => {
            const track = next.tracks[trackIndex];
            if (busId) track.outputBusId = busId;
            else delete track.outputBusId;
            const sends = (track.sends || []).filter(send => send.busId !== busId);
            if (sends.length) track.sends = sends;
            else delete track.sends;
        });
    }

    function addMixBus(): string {
        if (buses.length >= busLimit || !hasDocument || processing)
            return "";
        const id = backend.newAssemblyObjectId();
        mutate(next => {
            next.buses = (next.buses || []).concat({
                id: id,
                name: qsTr("Bus %1").arg(buses.length + 1),
                gainCentibels: 0,
                panPercent: 0,
                muted: false
            });
        });
        return id;
    }

    function removeMixBus(busId: string): void {
        mutate(next => {
            next.buses = (next.buses || []).filter(bus => bus.id !== busId);
            for (const track of next.tracks) {
                if (track.outputBusId === busId) delete track.outputBusId;
                if (!track.sends) continue;
                track.sends = track.sends.filter(send => send.busId !== busId);
                if (!track.sends.length) delete track.sends;
            }
        });
    }

    function setBusValue(busIndex: int, key: string, value: var): void {
        mutate(next => next.buses[busIndex][key] = value);
    }

    function deleteTrack(trackIndex: int): void {
        commitFocusedInput();
        if (trackIndex < 0 || trackIndex >= tracks.length || tracks.length <= 1 || totalClipCount() <= tracks[trackIndex].clips.length)
            return;
        mutate(next => next.tracks.splice(trackIndex, 1));
        reconcileSelection();
    }

    function setMasterValue(key: string, value: var): void {
        mutate(next => next.master[key] = value);
    }

    function setClipValue(key: string, value: var): void {
        const location = clipLocation(selectedClipId);
        if (location === null)
            return;
        mutate(next => next.tracks[location.trackIndex].clips[location.clipIndex][key] = value);
    }

    function moveClip(trackIndex: int, clipId: string, timelineStartMillis: real): void {
        const location = clipLocation(clipId);
        if (!location || processing) return;
        const clip = tracks[location.trackIndex].clips[location.clipIndex];
        if (!selectedClipIds.includes(clipId)) selectClip(trackIndex, clipId);
        const moved = Selection.move(tracks, selectedClipIds, timelineStartMillis - clip.timelineStartMillis);
        if (moved[location.trackIndex].clips[location.clipIndex].timelineStartMillis === clip.timelineStartMillis)
            return;
        // Placement is part of the prepared mix topology. A move cannot use
        // the live fader update, so there is no reason to project the graph twice.
        pushUndo();
        publishDocument(Object.assign({}, document, {tracks: moved}), true);
        dirty = authoredJson(document) !== savedDocumentJson;
        reconcileSelection();
    }

    function sourceSpansForClip(clip: var, originalDuration: real): var {
        // An Original needs no adjusted pin. Leave the native source list in the document.
        const source = clip.adjustmentRevisionId === 0 ? ({})
            : Editing.pinnedSource(clip, document.clipSources || [], libraryAssets);
        return source === null ? [] : Editing.sourceSpans(source, originalDuration);
    }

    function sourceDurationFor(clip: var): real {
        const asset = sourceAsset(clip);
        const spans = sourceSpansForClip(clip, asset ? asset.durationMillis : clip.sourceEndMillis);
        return spans.length ? spans[spans.length - 1].end : clip.sourceEndMillis;
    }
    function setClipTiming(key: string, value: real): void {
        if (!selectedClip)
            return;
        if (key === "timelineStartMillis")
            moveClip(selectedTrackIndex, selectedClipId, value);
        else
            patchClip(selectedClipId, Editing.trim(selectedClip, key === "sourceStartMillis" ? "left" : "right", value - selectedClip[key], sourceDurationFor(selectedClip)));
    }
    function deleteSelectedClip(): void {
        commitFocusedInput();
        applySelectionResult(Selection.remove(tracks, selectedClipIds));
    }

    function copySelectedClips(): void {
        commitFocusedInput();
        if (!hasDocument || processing) return;
        const copied = Selection.copy(tracks, selectedClipIds);
        if (!copied) return;
        clipClipboard = copied;
        clipboardAssemblyId = document.id;
    }

    function cutSelectedClips(): void {
        commitFocusedInput();
        if (!hasDocument || processing) return;
        const copied = Selection.copy(tracks, selectedClipIds);
        if (copied && applySelectionResult(Selection.remove(tracks, selectedClipIds))) {
            clipClipboard = copied;
            clipboardAssemblyId = document.id;
        }
    }

    function pasteClips(): void {
        commitFocusedInput();
        if (!canPasteClips) return;
        applySelectionResult(Selection.paste(tracks, clipClipboard, playheadMillis, () => backend.newAssemblyObjectId(), clipLimit));
    }

    function duplicateSelectedClip(): void {
        commitFocusedInput();
        applySelectionResult(Selection.duplicate(tracks, selectedClipIds, () => backend.newAssemblyObjectId(), clipLimit));
    }

    function splitSelectedClip(): void {
        commitFocusedInput();
        applySelectionResult(Selection.split(tracks, selectedClipIds, playheadMillis, () => backend.newAssemblyObjectId(), clipLimit));
    }

    function moveSelectedClipToTrack(delta: int): void {
        commitFocusedInput();
        applySelectionResult(Selection.moveTracks(tracks, selectedClipIds, delta));
    }

    function addTrack(): void {
        commitFocusedInput();
        if (!hasDocument || tracks.length >= trackLimit)
            return;
        const id = backend.newAssemblyObjectId();
        mutate(next => next.tracks.push({
                id: id,
                name: qsTr("Track %1").arg(next.tracks.length + 1),
                gainCentibels: 0,
                panPercent: 0,
                muted: false,
                solo: false,
                clips: []
            }));
        selectedTrackIndex = tracks.length - 1;
    }

    function totalClipCount(): int {
        let count = 0;
        for (const track of tracks)
            count += track.clips.length;
        return count;
    }

    function linearAssetDuration(asset: var): real {
        if (Number(asset.adjustmentRevision || 0) <= 0 || !asset.editSegments || asset.editSegments.length === 0)
            return Number(asset.durationMillis || 0);
        let duration = 0;
        for (const segment of asset.editSegments) {
            if (Number(segment.state) !== 2)
                duration += Number(segment.sourceEndMillis) - Number(segment.sourceStartMillis);
            duration += Number(segment.gapAfterMillis || 0);
        }
        return duration;
    }

    function addLibraryAsset(asset: var, role: string): void {
        commitFocusedInput();
        if (!asset || asset.assemblyId || totalClipCount() >= clipLimit)
            return;
        if (!hasDocument) {
            const created = backend.createSoundAssembly((independentMode ? qsTr("Untitled project") : qsTr("New memory")), [asset.id], "sequence");
            loadRevision(created);
            if (hasDocument && role === "material")
                mutate(next => next.tracks[0].clips[0].sourceRole = role);
            return;
        }
        const targetTrack = selectedTrackIndex >= 0 ? selectedTrackIndex : 0;
        const duration = linearAssetDuration(asset);
        if (duration <= 0 || playheadMillis + duration > 14400000) {
            presentError(qsTr("This sound has no usable duration."));
            return;
        }
        const clipId = backend.newAssemblyObjectId();
        mutate(next => next.tracks[targetTrack].clips.push({
                id: clipId,
                assetId: asset.id,
                sourceRole: role || "material",
                adjustmentRevisionId: Number(asset.adjustmentRevision || 0),
                sourceStartMillis: 0,
                sourceEndMillis: duration,
                timelineStartMillis: Math.round(playheadMillis),
                gainCentibels: 0,
                panPercent: 0,
                fadeInMillis: 0,
                fadeOutMillis: 0,
                fadeInCurve: "linear",
                fadeOutCurve: "linear",
                muted: false
            }));
        selectedClipId = clipId;
        selectedTrackIndex = targetTrack;
    }

    function formatTime(millis: real): string {
        const totalSeconds = Math.max(0, Math.floor(millis / 1000));
        const hours = Math.floor(totalSeconds / 3600);
        const minutes = Math.floor(totalSeconds % 3600 / 60);
        const seconds = totalSeconds % 60;
        return hours > 0 ? String(hours).padStart(2, "0") + ":" + String(minutes).padStart(2, "0") + ":" + String(seconds).padStart(2, "0") : String(minutes).padStart(2, "0") + ":" + String(seconds).padStart(2, "0");
    }

    function selectClip(trackIndex: int, clipId: string, modifiers: int, preserve: bool): void {
        commitFocusedInput();
        if (modifiers & (Qt.ControlModifier | Qt.MetaModifier | Qt.ShiftModifier)) {
            selectedClipIds = selectedClipIds.includes(clipId) ? selectedClipIds.filter(id => id !== clipId) : selectedClipIds.concat([clipId]);
            selectedClipId = selectedClipIds.includes(clipId) ? clipId : selectedClipIds[selectedClipIds.length - 1] || "";
        } else {
            if (!preserve || !selectedClipIds.includes(clipId)) selectedClipIds = [clipId];
            selectedClipId = clipId;
        }
        const location = clipLocation(selectedClipId);
        selectedTrackIndex = location ? location.trackIndex : trackIndex;
        forceActiveFocus();
    }
    function selectAllClips(): void {
        commitFocusedInput();
        selectedClipIds = tracks.reduce((all, track) => all.concat(track.clips.map(clip => clip.id)), []);
        selectedClipId = selectedClipIds[0] || "";
        reconcileSelection();
        forceActiveFocus();
    }

    function patchClip(clipId: string, patch: var, kind: string): void {
        const location = clipLocation(clipId);
        if (!location) return;
        if (kind === "move") {
            const resume = previewCurrent && playbackOwned && player.playing;
            const position = previewRangeStart + player.position;
            moveClip(location.trackIndex, clipId, patch.timelineStartMillis);
            if (resume && !player.active) {
                seekTo(position);
                // A move retains the already-resolved source pins. The recovery
                // checkpoint can persist the draft after playback has restarted.
                preparePlayback(document);
            }
            return;
        }
        mutate(next => next.tracks[location.trackIndex].clips[location.clipIndex] = clone(patch));
    }

    function snapPosition(position: real, length: real, excludedId: string, bypass: bool): var {
        const moving = length > 0 && selectedClipIds.includes(excludedId);
        const excluded = moving ? selectedClipIds : [excludedId];
        const points = [0, playheadMillis];
        for (const track of tracks) for (const clip of track.clips) {
            if (!excluded.includes(clip.id)) points.push(clip.timelineStartMillis, Editing.end(clip));
        }
        const clip = clipById(excludedId);
        const limit = moving ? Selection.moveLimits(tracks, selectedClipIds) : null;
        const low = limit ? clip.timelineStartMillis + limit.minimum : 0;
        const high = limit ? clip.timelineStartMillis + limit.maximum : 14400000 - length;
        const result = Editing.snap(Editing.clamp(position, low, high), length, points, tickStepSeconds * 1000, 8 * 1000 / pixelsPerSecond, snapping && !bypass, high);
        if (result.position < low) return {position: low, guide: -1};
        return result;
    }

    function crossfadeCandidate(): var {
        // Document replacement can arrive before the derived selection binding.
        // Resolve both clips from the same current track snapshot.
        const track = tracks[selectedTrackIndex];
        const selected = track ? track.clips.find(clip => clip.id === selectedClipId) : null;
        if (!selected)
            return null;
        const candidates = track.clips.filter(clip => clip.id !== selectedClipId).map(clip => Editing.crossfade(selected, clip)).filter(value => value);
        candidates.sort((a, b) => a.duration - b.duration);
        return candidates.length ? candidates[0] : null;
    }
    function crossfadeSelected(): void {
        commitFocusedInput();
        const candidate = crossfadeCandidate();
        if (!candidate)
            return;
        mutate(next => {
            for (const clip of next.tracks[selectedTrackIndex].clips) {
                if (clip.id === candidate.first) {
                    clip.fadeOutMillis = candidate.duration;
                    clip.fadeOutCurve = "equal_power";
                }
                if (clip.id === candidate.second) {
                    clip.fadeInMillis = candidate.duration;
                    clip.fadeInCurve = "equal_power";
                }
            }
        });
    }
    function rippleDelete(allTracks: bool): void {
        commitFocusedInput();
        const newId = () => backend.newAssemblyObjectId();
        const result = allTracks
            ? Selection.rippleProject(document, Selection.ranges(tracks, selectedClipIds), newId, clipLimit, volumeAutomationPointLimit)
            : Selection.ripple(tracks, selectedClipIds, newId, clipLimit);
        if (applySelectionResult(result)) seekTo(result.position);
    }

    function roughCutDraft(base: var, edits: var, music: bool): var {
        const ranges = edits.map(edit => ({start: edit.start_ms, end: edit.end_ms}));
        const candidate = Selection.rippleProject(base, ranges, () => backend.newAssemblyObjectId(), clipLimit, volumeAutomationPointLimit);
        if (candidate.error) return null;
        const tracks = music ? RoughCut.smoothMusicJoins(candidate.tracks, edits) : candidate.tracks;
        if (!tracks) return null;
        const pinned = new Map((base.clipSources || []).map(source => [source.clipId, source]));
        const clipSources = [];
        for (const track of tracks) {
            for (const clip of track.clips) {
                const source = pinned.get(candidate.clipOrigins.get(clip.id) || clip.id);
                if (!source) return null;
                clipSources.push(source.clipId === clip.id ? source : Object.assign({}, source, {clipId: clip.id}));
            }
        }
        return Object.assign(copyAssembly(base), {tracks: tracks, buses: candidate.buses,
            markers: candidate.markers, clipSources: clipSources});
    }

    function adoptRoughCut(base: var, revision: var): bool {
        if (!hasDocument || dirty || processing || !revision
            || base.revisionId !== document.revisionId || authoredJson(base) !== authoredJson(document)) return false;
        const authored = Object.assign({}, revision, savedRevisionBase);
        delete authored.clipSources;
        const saved = backend.saveSoundAssembly(authored);
        if (!saved || saved.error) {
            if (saved && saved.errorCode === "assembly_revision_conflict") revisionConflict = true;
            presentError(saved && saved.error ? saved.error : qsTr("The assembly version could not be saved."));
            return false;
        }
        acceptClipRevision(saved);
        return true;
    }

    function auditionInsert(role: string, bus: bool, stripId: string, index: int): void {
        commitFocusedInput();
        if (!hasDocument || processing || previewRangeStart >= previewRangeEnd)
            return;
        let pair = insertAuditionPair;
        if (!pair) {
            stopTransport();
            materialPlayer.stop();
            let wet = document;
            if (dirty) {
                const authored = Object.assign({}, document, savedRevisionBase);
                delete authored.clipSources;
                wet = backend.resolveSoundAssemblyDraft(authored);
                if (wet.error) {
                    presentError(wet.error);
                    return;
                }
            }
            const key = bus ? "buses" : "tracks";
            const strips = wet[key].slice();
            const stripIndex = strips.findIndex(item => item.id === stripId);
            const strip = strips[stripIndex];
            if (!strip?.inserts?.[index]?.enabled) return;
            const inserts = strip.inserts.slice();
            inserts[index] = Object.assign({}, inserts[index], {enabled: false});
            strips[stripIndex] = Object.assign({}, strip, {inserts});
            pair = {dry: Object.assign({}, wet, {[key]: strips}), wet, bus, stripId, slot: index};
        }
        insertAudition.play(role, pair.dry, pair.wet, previewRangeStart, previewRangeEnd,
            previewRangeEnd, playheadMillis);
        if (insertAuditionActive) {
            insertAuditionPair = pair;
            insertAuditionIndex = index;
        }
    }

    function stopInsertAudition(): void {
        if (insertAuditionActive) insertAudition.stop();
    }

    function stopPlayback(): void {
        stopInsertAudition();
        const owned = playbackOwned;
        playbackOwned = false;
        if (owned) player.stop();
    }
    function stopTransport(): void {
        stopPlayback();
        if (pendingPreviewJson || soundAssemblyController.preparingPlayback) {
            pendingPreviewJson = "";
            soundAssemblyController.cancel();
        }
    }
    function togglePlayback(): void {
        commitFocusedInput();
        if (insertAuditionActive) {
            stopInsertAudition();
            return;
        }
        if (transportBusy) {
            pendingPreviewJson = "";
            soundAssemblyController.cancel();
            return;
        }
        if (!hasDocument)
            return;
        materialPlayer.stop();
        if (previewCurrent) {
            if (playbackOwned && player.active)
                player.togglePause();
            else {
                playbackOwned = true;
                soundAssemblyController.playPreview(Math.round(playheadMillis < previewRangeStart || playheadMillis >= previewRangeEnd ? 0 : playheadMillis - previewRangeStart));
            }
        } else
            preview();
    }
    function laneXAtTime(millis: real): real {
        return Theme.timelineEndPadding + millis * pixelsPerSecond / 1000;
    }
    function timeAtLaneX(x: real): real {
        return (x - Theme.timelineEndPadding) * 1000 / pixelsPerSecond;
    }
    function seekTo(position: real): void {
        playheadMillis = Editing.clamp(Math.round(position), 0, durationMillis);
        if (insertAuditionActive) {
            if (playheadMillis >= previewRangeStart && playheadMillis < previewRangeEnd)
                insertAudition.seek(playheadMillis - previewRangeStart);
            else
                stopInsertAudition();
        }
        if (pendingPreviewJson === previewKey && soundAssemblyController.running)
            previewStartMillis = playheadMillis < previewRangeStart || playheadMillis >= previewRangeEnd ? previewRangeStart : playheadMillis;
        if (playbackOwned && previewCurrent && player.active)
            player.seek(Math.round(Editing.clamp(playheadMillis - previewRangeStart, 0, previewRangeEnd - previewRangeStart)));
    }
    function revealTime(position: real): void {
        timelineFlick.contentX = Editing.clamp(laneXAtTime(position) - laneViewportWidth / 2,
            0, Math.max(0, timelineWidth - laneViewportWidth));
    }
    function revealPlaybackPosition(): void {
        if (!visible || !followPlayback
            || !(insertAuditionActive && materialPlayer.playing
                || playbackOwned && previewCurrent && player.playing))
            return;
        const x = laneXAtTime(playheadMillis);
        if (x < timelineFlick.contentX || x > timelineFlick.contentX + laneViewportWidth - 50)
            timelineFlick.contentX = Editing.clamp(x - 50, 0, Math.max(0, timelineWidth - laneViewportWidth));
    }
    readonly property alias exactTimeDialog: projectTime
    TimeRangeDialog {
        id: projectTime
        rangeMode: false; maximumMillis: workspace.durationMillis
        contextKey: workspace.hasDocument ? workspace.document.id : ""
        onRequested: (start,end) => {
            workspace.seekTo(start);
            workspace.revealTime(start);
            workspace.forceActiveFocus();
        }
    }
    TimeRangeDialog {
        id: exactRange
        maximumMillis: workspace.durationMillis
        contextKey: workspace.hasDocument ? workspace.document.id : ""
        onRequested: (start, end) => {
            workspace.selectTimeRange(start, end);
            workspace.fitSelection();
            workspace.forceActiveFocus();
        }
    }
    function fitProject(): void {
        if (!hasDocument) return;
        if (!visible || laneViewportWidth <= 80) { fitPending = true; return; }
        fitPending = false;
        pixelsPerSecond = Editing.clamp((laneViewportWidth - 2 * Theme.timelineEndPadding) * 1000 / Math.max(1000, durationMillis), 0.02, 800);
        timelineFlick.contentX = 0;
    }
    function fitSelection(): void {
        if (!editingRange)
            return;
        pixelsPerSecond = Editing.clamp((laneViewportWidth - 80) * 1000 / Math.max(10, editingRange.end - editingRange.start), 0.02, 800);
        Qt.callLater(() => { if (editingRange) timelineFlick.contentX = Math.max(0, laneXAtTime(editingRange.start) - 40); });
    }
    function zoomBy(factor: real): void {
        const anchor = Math.max(0, laneXAtTime(playheadMillis) - timelineFlick.contentX);
        pixelsPerSecond = Editing.clamp(pixelsPerSecond * factor, 0.02, 800);
        timelineFlick.contentX = Editing.clamp(laneXAtTime(playheadMillis) - anchor, 0, Math.max(0, timelineWidth - laneViewportWidth));
    }
    function refreshWaveforms(): void {
        const ids = [];
        for (const track of tracks)
            for (const clip of track.clips)
                if (ids.indexOf(clip.assetId) < 0)
                    ids.push(clip.assetId);
        assemblyWaveforms.setSources(ids);
    }
    onTracksChanged: refreshWaveforms()
    onDurationMillisChanged: {
        if (timeSelection && timeSelection.end > durationMillis) {
            if (timeSelection.start < durationMillis)
                timeSelection = {start: timeSelection.start, end: durationMillis};
            else
                clearTimeSelection();
        }
        if (playheadMillis > durationMillis)
            playheadMillis = durationMillis;
    }
    onLaneViewportWidthChanged: if (fitPending && visible) Qt.callLater(fitProject)
    onVisibleChanged: {
        if (visible && fitPending) Qt.callLater(fitProject);
        if (!visible) {
            versionHistory.close();
            if (pendingPreviewJson) {
                pendingPreviewJson = "";
                soundAssemblyController.cancel();
            }
            stopPlayback();
        }
    }
    Keys.onPressed: event => {
        if (!hasDocument)
            return;
        const command = event.modifiers & (Qt.ControlModifier | Qt.MetaModifier);
        if (event.key === Qt.Key_Space && event.modifiers === Qt.NoModifier)
            togglePlayback();
        else if (processing)
            return;
        else if (event.key === Qt.Key_Escape && timeSelection)
            clearTimeSelection();
        else if (event.key === Qt.Key_S && !command)
            splitSelectedClip();
        else if (event.key === Qt.Key_M && !command)
            addMarker((event.modifiers & Qt.ShiftModifier) !== 0);
        else if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right) && (event.modifiers & Qt.AltModifier))
            navigateMarker(event.key === Qt.Key_Left ? -1 : 1);
        else if (event.key === Qt.Key_A && command)
            selectAllClips();
        else if (event.key === Qt.Key_C && command)
            copySelectedClips();
        else if (event.key === Qt.Key_X && command)
            cutSelectedClips();
        else if (event.key === Qt.Key_V && command)
            pasteClips();
        else if (event.key === Qt.Key_D && command)
            duplicateSelectedClip();
        else if (event.key === Qt.Key_Z && command) {
            if (event.modifiers & Qt.ShiftModifier)
                redo();
            else
                undo();
        } else if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
            if (event.modifiers & Qt.ShiftModifier)
                rippleDelete();
            else
                deleteSelectedClip();
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            const step = (event.modifiers & Qt.ShiftModifier ? 100 : 10) * (event.key === Qt.Key_Left ? -1 : 1);
            if (selectedClip)
                moveClip(selectedTrackIndex, selectedClipId, selectedClip.timelineStartMillis + step);
        } else if (event.key === Qt.Key_Home)
            seekTo(0);
        else if (event.key === Qt.Key_F)
            fitProject();
        else if (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal)
            zoomBy(1.3);
        else if (event.key === Qt.Key_Minus)
            zoomBy(1 / 1.3);
        else
            return;
        event.accepted = true;
    }

    EchoMenu {
        id: clipMenu
        EchoMenuItem {
            text: qsTr("Edit this clip’s sound")
            icon.source: "qrc:/EchoDesktop/icons/edit.svg"
            onTriggered: workspace.openClipEditor()
        }
        EchoMenuItem {
            text: qsTr("Clip effects…")
            icon.source: "qrc:/EchoDesktop/icons/equalizer.svg"
            enabled: !!workspace.selectedClip && !workspace.processing
            onTriggered: workspace.openClipEditor(true)
        }
        EchoMenuSeparator {}
        EchoMenuItem {
            text: qsTr("Split at playhead")
            icon.source: "qrc:/EchoDesktop/icons/scissors.svg"
            onTriggered: workspace.splitSelectedClip()
        }
        EchoMenuItem { text: qsTr("Copy clips"); icon.source: "qrc:/EchoDesktop/icons/copy.svg"; enabled: workspace.selectionCount > 0; onTriggered: workspace.copySelectedClips() }
        EchoMenuItem { text: qsTr("Cut clips"); icon.source: "qrc:/EchoDesktop/icons/scissors.svg"; enabled: workspace.selectionCount > 0 && workspace.totalClipCount() > workspace.selectionCount; onTriggered: workspace.cutSelectedClips() }
        EchoMenuItem { text: qsTr("Paste clips at playhead"); icon.source: "qrc:/EchoDesktop/icons/plus.svg"; enabled: workspace.canPasteClips; onTriggered: workspace.pasteClips() }
        EchoMenuItem {
            text: qsTr("Duplicate after selection")
            icon.source: "qrc:/EchoDesktop/icons/copy.svg"
            onTriggered: workspace.duplicateSelectedClip()
        }
        EchoMenuItem {
            text: qsTr("Crossfade overlap")
            icon.source: "qrc:/EchoDesktop/icons/fade-equal-power.svg"
            enabled: workspace.crossfadeCandidate() !== null
            onTriggered: workspace.crossfadeSelected()
        }
        EchoMenuSeparator {}
        EchoMenuItem {
            text: qsTr("Delete selected clips")
            icon.source: "qrc:/EchoDesktop/icons/clear-selection.svg"
            destructive: true
            enabled: workspace.totalClipCount() > 1
            onTriggered: workspace.deleteSelectedClip()
        }
        EchoMenuItem {
            text: qsTr("Ripple delete time ranges on selected tracks")
            icon.source: "qrc:/EchoDesktop/icons/clear-selection.svg"
            destructive: true
            enabled: workspace.totalClipCount() > 1
            onTriggered: workspace.rippleDelete(false)
        }
        EchoMenuItem {
            text: qsTr("Ripple delete time ranges on all tracks")
            icon.source: "qrc:/EchoDesktop/icons/clear-selection.svg"
            destructive: true
            enabled: workspace.selectionCount > 0 && workspace.totalClipCount() > workspace.selectionCount
            onTriggered: workspace.rippleDelete(true)
        }
        EchoMenuSeparator {}
        EchoMenuItem { text: qsTr("Select all clips"); icon.source: "qrc:/EchoDesktop/icons/fit-selection.svg"; onTriggered: workspace.selectAllClips() }
    }
    Connections {
        target: player
        function onStateChanged(): void {
            if (workspace.playbackOwned && player.errorText) {
                workspace.playbackOwned=false;
                workspace.presentError(player.errorText);
                return;
            }
            if (!player.active && workspace.visible && workspace.playbackOwned && workspace.previewCurrent && workspace.loopPreview)
                Qt.callLater(() => {
                    if (!player.active && workspace.playbackOwned && workspace.previewCurrent && workspace.loopPreview)
                        soundAssemblyController.playPreview();
                });
        }
        function onPositionChanged(): void {
            if (!workspace.visible || !workspace.playbackOwned || !workspace.previewCurrent)
                return;
            workspace.playheadMillis = workspace.previewRangeStart + player.position;
            if (workspace.followPlayback && player.playing)
                Qt.callLater(workspace.revealPlaybackPosition);
        }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        SoundSourceBrowser {
            id: sourceBrowser
            objectName: "assemblySourceBrowser"
            visible: workspace.sourcesVisible
            Layout.preferredWidth: Theme.editorRailWidth
            Layout.minimumWidth: Theme.editorRailWidth
            Layout.maximumWidth: Theme.editorRailWidth
            Layout.fillHeight: true
            editorMode: true
            recordAvailable: workspace.independentMode
            recordEnabled: workspace.waveActionsEnabled
            assemblyId: workspace.hasDocument ? workspace.document.id : ""
            projectDocument: workspace.document
            onAddRequested: (asset, role) => workspace.addLibraryAsset(asset, role)
            onOpenAssemblyRequested: id => workspace.openAssembly(id)
            onRecordRequested: workspace.recordSourceRequested()
        }
        Rectangle {
            visible: workspace.sourcesVisible
            Layout.fillHeight: true
            implicitWidth: 1
            color: Theme.border
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            Rectangle {
                objectName: "assemblyWorkbenchToolbar"
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.workbenchBarHeight
                color: Theme.chrome

                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.border
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spaceMd
                    anchors.rightMargin: Theme.spaceMd
                    spacing: 5

                    EchoIconButton {
                        objectName: "toggleAssemblySources"
                        source: "qrc:/EchoDesktop/icons/panel-left.svg"
                        toolTipText: workspace.sourcesVisible ? qsTr("Hide sources") : qsTr("Show sources")
                        focusPolicy: Qt.TabFocus
                        selected: workspace.sourcesVisible
                        onClicked: workspace.sourcesVisible = !workspace.sourcesVisible
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 112
                        Layout.preferredWidth: 228
                        Layout.maximumWidth: 262
                        implicitHeight: Theme.controlHeight
                        radius: Theme.controlRadius
                        color: Theme.control
                        border.color: assemblyName.activeFocus || projectPicker.activeFocus ? Theme.focusRing : Theme.border

                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: 1
                            spacing: 0

                            EchoTextField {
                                id: assemblyName
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                font.pixelSize: Theme.fontBody
                                topPadding: 0
                                bottomPadding: 0
                                verticalAlignment: TextInput.AlignVCenter
                                enabled: workspace.hasDocument
                                text: workspace.hasDocument ? workspace.document.name : ""
                                placeholderText: workspace.assemblies.length > 0 ? qsTr("Choose a project") : qsTr("Assembly name")
                                background: Item {}
                                onEditingFinished: {
                                    if (workspace.hasDocument && text.trim().length > 0 && text !== workspace.document.name)
                                        workspace.mutate(next => next.name = text.trim());
                                }
                            }
                            Rectangle {
                                visible: projectPicker.visible
                                Layout.preferredWidth: 1
                                Layout.preferredHeight: 14
                                color: Theme.border
                            }
                            EchoComboBox {
                                id: projectPicker
                                objectName: "assemblyProjectPicker"
                                visible: workspace.assemblies.length > 0
                                Layout.preferredHeight: Theme.compactControlHeight
                                indicatorOnly: true
                                popupMinimumWidth: Math.max(224, parent.width)
                                popup.x: -projectPicker.x
                                Accessible.name: qsTr("Choose a project")
                                ToolTip.visible: hovered && !popup.visible
                                ToolTip.text: qsTr("Choose a project")
                                ToolTip.delay: 600
                                model: workspace.assemblies
                                textRole: "name"
                                selectionIndex: workspace.assemblies.findIndex(value => workspace.hasDocument && value.assemblyId === workspace.document.id)
                                onActivated: index => workspace.openAssembly(workspace.assemblies[index].assemblyId)
                            }
                        }
                    }
                    Item { Layout.fillWidth: true }

                    EchoIconButton {
                        objectName: "assemblyAddSound"
                        source: "qrc:/EchoDesktop/icons/plus.svg"
                        toolTipText: qsTr("Add sound")
                        enabled: (workspace.hasDocument || workspace.independentMode) && workspace.totalClipCount() < workspace.clipLimit
                        onClicked: {
                            if (!workspace.sourcesVisible)
                                sourceBrowser.sourceTab = workspace.independentMode ? 0 : 2;
                            workspace.sourcesVisible = true;
                            sourceBrowser.focusSearch();
                        }
                    }

                    EchoIconButton {
                        objectName: "assemblyVoxDubbing"
                        source: "qrc:/EchoDesktop/icons/waveform.svg"
                        toolTipText: qsTr("Vox dubbing…")
                        visible: workspace.independentMode
                        enabled: workspace.hasDocument && workspace.waveActionsEnabled
                        onClicked: workspace.voxDubbingRequested()
                    }
                    EchoIconButton {
                        objectName: "assemblyRhythmCue"
                        source: "qrc:/EchoDesktop/icons/album.svg"
                        toolTipText: qsTr("Rhythm cues…")
                        visible: workspace.independentMode
                        enabled: workspace.hasDocument && workspace.waveActionsEnabled
                        onClicked: workspace.rhythmCueRequested()
                    }
                    Text {
                        objectName: "assemblyOperationStatus"
                        visible: workspace.processing || workspace.delivering
                        text: workspace.delivering && exportDialog.revision
                            ? qsTr("Exporting revision %1 · %2%")
                                .arg(exportDialog.revision.revisionNumber).arg(Math.round(workspace.operationProgress * 100))
                            : qsTr("Preparing %1%").arg(Math.round(workspace.operationProgress * 100))
                        color: Theme.textSecondary
                        font.pixelSize: Theme.fontMeta
                    }

                    EchoIconButton {
                        visible: workspace.independentMode
                        source: "qrc:/EchoDesktop/icons/dynamics.svg"
                        toolTipText: qsTr("AI audio repair")
                        enabled: !!workspace.timelineEditSelection && workspace.waveActionsEnabled
                        onClicked: workspace.audioRepairRequested()
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/marker.svg"
                        toolTipText: qsTr("Markers & ranges")
                        selected: workspace.markersVisible && workspace.inspectorSpaceAvailable
                        onClicked: {
                            workspace.markersVisible = !workspace.inspectorSpaceAvailable || !workspace.markersVisible;
                            workspace.mixerVisible = false;
                            if (!workspace.inspectorSpaceAvailable)
                                workspace.inspectorSpaceRequested();
                        }
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/tune.svg"
                        toolTipText: qsTr("Show clip inspector")
                        selected: workspace.inspectorSpaceAvailable && workspace.inspectorVisible
                            && !workspace.markersVisible && !workspace.mixerVisible
                        onClicked: {
                            workspace.inspectorVisible = !workspace.inspectorSpaceAvailable
                                || workspace.markersVisible || workspace.mixerVisible || !workspace.inspectorVisible;
                            workspace.markersVisible = false;
                            workspace.mixerVisible = false;
                            if (!workspace.inspectorSpaceAvailable)
                                workspace.inspectorSpaceRequested();
                        }
                    }
                    EchoIconButton {
                        objectName: "assemblyMixerButton"
                        source: "qrc:/EchoDesktop/icons/equalizer.svg"
                        toolTipText: qsTr("Mixer")
                        focusPolicy: Qt.TabFocus
                        selected: workspace.inspectorSpaceAvailable && workspace.mixerVisible
                        enabled: workspace.hasDocument
                        onClicked: {
                            if (selected) workspace.mixerVisible = false;
                            else workspace.openTrackMixer(workspace.selectedTrackIndex);
                        }
                    }

                    EchoButton {
                        visible: !workspace.independentMode
                        text: qsTr("Keep in memories")
                        enabled: workspace.hasDocument && !workspace.processing && !workspace.delivering
                        onClicked: workspace.keepMemory()
                    }

                    EchoIconButton {
                        visible: !workspace.independentMode
                        objectName: "assemblyMemoryInfo"
                        source: "qrc:/EchoDesktop/icons/memory-info.svg"
                        toolTipText: qsTr("Memory information")
                        accessibleName: toolTipText
                        enabled: workspace.hasDocument
                        onClicked: memoryInfo.present(workspace.document.id, true)
                    }
                    EchoIconButton {
                        objectName: "assemblyHistoryButton"
                        source: "qrc:/EchoDesktop/icons/history.svg"
                        toolTipText: qsTr("Compare project versions")
                        enabled: workspace.hasDocument && !workspace.processing
                        onClicked: versionHistory.present()
                    }

                    EchoIconButton {
                        objectName: "assemblyVolumeAutomationButton"
                        source: "qrc:/EchoDesktop/icons/fade-equal-power.svg"
                        toolTipText: qsTr("Volume automation")
                        selected: workspace.volumeAutomationVisible
                        enabled: workspace.hasDocument
                        onClicked: {
                            if (selected) workspace.volumeAutomationVisible = false;
                            else workspace.openVolumeAutomation("", false);
                        }
                    }

                    EchoIconButton {
                        id: assemblyActions
                        source: "qrc:/EchoDesktop/icons/more-horizontal.svg"
                        toolTipText: qsTr("Assembly actions")
                        enabled: workspace.hasDocument
                        focusPolicy: Qt.TabFocus
                        selected: assemblyMenu.opened
                        onClicked: assemblyMenu.popupBelow(assemblyActions, true)
                    }
                }

                EchoMenu {
                    id: assemblyMenu
                    EchoMenuItem {
                        text: qsTr("Mixdown…")
                        icon.source: "qrc:/EchoDesktop/icons/export.svg"
                        enabled: workspace.canExport
                        onTriggered: workspace.exportMix()
                    }
                    EchoMenuItem {
                        text: qsTr("Export time selection…")
                        icon.source: "qrc:/EchoDesktop/icons/crop.svg"
                        enabled: !!workspace.selectedTimeRange && workspace.canExport
                        onTriggered: workspace.exportMix(workspace.selectedTimeRange)
                    }
                    EchoMenuItem {
                        text: qsTr("Archive assembly")
                        icon.source: "qrc:/EchoDesktop/icons/album.svg"
                        enabled: !workspace.processing && !workspace.delivering
                        onTriggered: workspace.archiveCurrentAssembly()
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                visible: workspace.processing || workspace.delivering
                spacing: Theme.spaceSm
                ProgressBar {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 3
                    from: 0
                    to: 1
                    value: workspace.operationProgress
                }
                EchoButton {
                    objectName: "cancelAssemblyDelivery"
                    visible: workspace.deliveryController.exporting
                    enabled: !workspace.deliveryController.cancellingExport
                    ghost: true
                    text: workspace.deliveryController.cancellingExport ? qsTr("Cancelling…") : qsTr("Cancel export")
                    onClicked: workspace.deliveryController.cancelExport()
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.editorStripHeight
                color: Theme.panelRaised
                RowLayout {
                    x: 10
                    height: parent.height
                    width: workspace.trackHeaderWidth - 20
                    spacing: 4
                    Text {
                        text: qsTr("Tracks")
                        font.pixelSize: Theme.fontReading
                        font.weight: Font.DemiBold
                        color: Theme.textPrimary
                        Layout.fillWidth: true
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/plus.svg"
                        toolTipText: qsTr("Add track")
                        enabled: workspace.hasDocument && workspace.tracks.length < workspace.trackLimit
                        onClicked: workspace.addTrack()
                    }
                }
                SoundAssemblyRuler {
                    id: ruler
                    x: workspace.trackHeaderWidth
                    width: parent.width - x
                    height: parent.height
                    workspace: workspace
                }
            }
            SoundAssemblyMarkerLane {
                Layout.fillWidth: true
                Layout.preferredHeight: 28
                visible: workspace.markers.length > 0
                workspace: workspace
            }
            AssemblyVolumeAutomation {
                Layout.fillWidth: true
                visible: workspace.volumeAutomationVisible && workspace.hasDocument
                workspace: workspace
            }
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Flickable {
                    id: timelineFlick
                    objectName: "assemblyTimeline"
                    anchors.fill: parent
                    contentWidth: workspace.trackHeaderWidth + workspace.timelineWidth
                    contentHeight: Math.max(height, trackColumn.height + 30)
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    acceptedButtons: Qt.MiddleButton
                    Column {
                        id: trackColumn
                        width: timelineFlick.contentWidth
                        spacing: 1
                        enabled: !workspace.processing
                        Repeater {
                            objectName: "assemblyTimelineTracks"
                            model: timelineTrackModel
                            delegate: SoundAssemblyTrack {
                                required property string trackId
                                required property int index
                                width: trackColumn.width
                                automationEditing: workspace.automationEditing
                                sourceAssets: workspace.libraryAssets
                                sourceSpansForClip: workspace.sourceSpansForClip
                                waveforms: assemblyWaveforms.sourceWaveforms
                                snapPosition: workspace.snapPosition
                                horizontalOffset: timelineFlick.contentX
                                viewportWidth: timelineFlick.width
                                laneInViewport: y + 2 * height >= timelineFlick.contentY
                                    && y - height <= timelineFlick.contentY + timelineFlick.height
                                anySolo: workspace.tracks.some(track => track.solo)
                                track: workspace.tracks.find(item => item.id === trackId) || workspace.emptyTimelineTrack
                                trackIndex: index
                                trackSelected: index === workspace.selectedTrackIndex
                                pixelsPerSecond: workspace.pixelsPerSecond
                                playheadMillis: workspace.playheadMillis
                                selectedClipId: workspace.selectedClipId
                                selectedClipIds: workspace.selectedClipIds
                                groupMoveId: workspace.groupMoveId
                                groupMoveDelta: workspace.groupMoveDelta
                                onMovePreviewRequested: (clipId, delta) => { workspace.groupMoveId = clipId; workspace.groupMoveDelta = delta; }
                                canDeleteTrack: workspace.tracks.length > 1 && workspace.totalClipCount() > track.clips.length
                                headerWidth: workspace.trackHeaderWidth
                                timelineWidth: workspace.timelineWidth
                                onSourceDropped: (asset, targetTrack, positionMillis) => {
                                    workspace.selectedTrackIndex = targetTrack;
                                    workspace.playheadMillis = positionMillis;
                                    workspace.addLibraryAsset(asset, sourceBrowser.roleFor(asset));
                                }
                                onClipEditRequested: (trackIndex, clipId) => {
                                    workspace.selectClip(trackIndex, clipId);
                                    workspace.openClipEditor();
                                }
                                onTrackValueRequested: (trackIndex, key, value) => workspace.setTrackValue(trackIndex, key, value)
                                onTrackPreviewRequested: (trackIndex, key, value) => workspace.previewTrackValue(trackIndex, key, value)
                                meterPeaks: workspace.trackMeterPeaks[index] || ({})
                                onTrackMixResetRequested: trackIndex => workspace.mutate(next => {
                                        next.tracks[trackIndex].gainCentibels = 0;
                                        next.tracks[trackIndex].panPercent = 0;
                                    })
                                onTrackDeleteRequested: workspace.deleteTrack(trackIndex)
                                onTrackMixerRequested: trackIndex => workspace.openTrackMixer(trackIndex)
                                onTrackEffectsRequested: trackIndex => workspace.openTrackEffects(trackIndex)
                                onVolumeAutomationRequested: workspace.openVolumeAutomation(modelData, false)
                                onClipSelected: (trackIndex, clipId, modifiers, preserve) => workspace.selectClip(trackIndex, clipId, modifiers, preserve)
                                onClipPatchRequested: (clipId, patch, kind) => workspace.patchClip(clipId, patch, kind)
                                onContextRequested: clipMenu.popup()
                                onGuideChanged: position => workspace.snapGuideMillis = position
                                onSeekRequested: position => {
                                    workspace.forceActiveFocus();
                                    workspace.seekTo(position);
                                }
                            }
                        }
                    }
                    ScrollBar.horizontal: ScrollBar {
                        policy: ScrollBar.AsNeeded
                    }
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                    }
                }
                Item {
                    x: workspace.trackHeaderWidth
                    width: parent.width - x
                    height: parent.height
                    clip: true
                    Rectangle {
                        visible: !!ruler.shownRange
                        x: ruler.shownRange ? workspace.laneXAtTime(ruler.shownRange.start) - workspace.scrollPosition : 0
                        width: ruler.shownRange ? workspace.laneXAtTime(ruler.shownRange.end) - workspace.laneXAtTime(ruler.shownRange.start) : 0
                        height: parent.height
                        color: Qt.alpha(Theme.accent, 0.14)
                        border.color: Qt.alpha(Theme.accent, 0.5)
                    }
                    Rectangle {
                        objectName: "assemblyReviewSourceRange"
                        readonly property var range: workspace.reviewSourceRange
                        visible: !!range
                        x: range ? workspace.laneXAtTime(range.start) - workspace.scrollPosition : 0
                        width: range ? workspace.laneXAtTime(range.end) - workspace.laneXAtTime(range.start) : 0
                        height: Math.max(0, Math.min(parent.height, trackColumn.height - timelineFlick.contentY))
                        color: Qt.alpha(Theme.accent, 0.1)
                        border.color: Theme.accentBorder
                    }
                    Repeater {
                        model: Math.ceil(parent.width / workspace.tickStepPixels) + 2
                        delegate: Rectangle {
                            required property int index
                            readonly property int tick: workspace.firstVisibleTick + index
                            x: Theme.timelineEndPadding + tick * workspace.tickStepPixels - workspace.scrollPosition
                            width: 1
                            height: parent.height
                            color: Qt.alpha(Theme.borderStrong, 0.18)
                        }
                    }
                    Rectangle {
                        x: workspace.laneXAtTime(workspace.playheadMillis) - workspace.scrollPosition
                        width: 1
                        height: parent.height
                        color: Theme.accent
                    }
                    Rectangle {
                        visible: workspace.snapGuideMillis >= 0
                        x: workspace.laneXAtTime(workspace.snapGuideMillis) - workspace.scrollPosition
                        width: 1
                        height: parent.height
                        color: Theme.warningText
                    }
                }
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.transportHeight
                color: Theme.chrome
                Rectangle {
                    width: parent.width
                    height: 1
                    color: Theme.border
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 6
                    enabled: !workspace.musicReviewVisible
                    EchoIconButton {
                        objectName: "assemblyPreviewButton"
                        text: workspace.insertAuditionActive ? qsTr("Stop comparison")
                            : workspace.transportBusy ? qsTr("Cancel")
                            : workspace.playbackOwned && player.playing ? qsTr("Pause") : qsTr("Preview")
                        source: workspace.transportBusy || workspace.insertAuditionActive ? "qrc:/EchoDesktop/icons/stop.svg"
                              : workspace.playbackOwned && player.playing ? "qrc:/EchoDesktop/icons/pause.svg"
                              : "qrc:/EchoDesktop/icons/play.svg"
                        toolTipText: text
                        enabled: workspace.hasDocument
                        buttonSize: Theme.transportPlaySize
                        iconSize: 18
                        focusPolicy: Qt.TabFocus
                        primary: true
                        onClicked: workspace.togglePlayback()
                    }
                    EchoIconButton {
                        objectName: "stopAssemblyTransport"
                        source: "qrc:/EchoDesktop/icons/stop.svg"
                        toolTipText: qsTr("Stop and return to start")
                        onClicked: {
                            workspace.stopTransport();
                            workspace.seekTo(0);
                        }
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/loop.svg"
                        toolTipText: qsTr("Loop preview")
                        selected: workspace.loopPreview
                        onClicked: workspace.loopPreview = !workspace.loopPreview
                    }
                    Text {
                        text: workspace.formatTime(workspace.playheadMillis) + "." + String(Math.floor(workspace.playheadMillis % 1000)).padStart(3, "0")
                        color: workspace.musicReviewVisible ? Theme.textMuted : Theme.textPrimary
                        font.family: "Menlo"
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        Layout.preferredWidth: 97
                    }
                    Rectangle {
                        Layout.preferredWidth: 1
                        Layout.preferredHeight: 18
                        color: Theme.border
                    }
                    EchoIconButton {
                        objectName: "goToProjectTimeButton"
                        source: "qrc:/EchoDesktop/icons/clock.svg"
                        toolTipText: qsTr("Go to time")
                        enabled: workspace.durationMillis > 0 && !workspace.transportBusy
                        onClicked: projectTime.present(workspace.playheadMillis,workspace.playheadMillis)
                    }
                    EchoIconButton {
                        objectName: "assemblyExactRangeButton"
                        source: "qrc:/EchoDesktop/icons/crop.svg"
                        toolTipText: qsTr("Select exact time range · Shift-drag the ruler")
                        accessibleName: qsTr("Select exact time range")
                        enabled: workspace.durationMillis > 0 && !workspace.processing
                        onClicked: {
                            const range = workspace.editingRange;
                            const start = Math.min(workspace.playheadMillis, Math.max(0, workspace.durationMillis - 1000));
                            exactRange.present(range ? range.start : start,
                                range ? range.end : Math.min(workspace.durationMillis, start + 1000));
                        }
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                        toolTipText: qsTr("Clear time selection")
                        visible: !!workspace.timeSelection
                        onClicked: workspace.clearTimeSelection()
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/snap.svg"
                        accessibleName: qsTr("Snap")
                        toolTipText: qsTr("Snap to clips, playhead and grid · Hold Shift to bypass")
                        focusPolicy: Qt.TabFocus
                        checkable: true
                        checked: workspace.snapping
                        onClicked: workspace.snapping = checked
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/follow-playhead.svg"
                        toolTipText: qsTr("Follow playback")
                        selected: workspace.followPlayback
                        onClicked: workspace.followPlayback = !workspace.followPlayback
                    }
                    Item {
                        Layout.fillWidth: true
                    }
                    Text {
                        visible: workspace.previewBuffering
                        text: qsTr("Buffering audio…")
                        font.pixelSize: Theme.fontMeta
                        color: Theme.textSecondary
                    }
                    Text {
                        visible: workspace.selectionCount > 1
                        text: qsTr("%1 clips selected").arg(workspace.selectionCount)
                        font.pixelSize: Theme.fontMeta
                        color: Theme.textSecondary
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/fit-all.svg"
                        toolTipText: qsTr("Fit project (F)")
                        onClicked: workspace.fitProject()
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/fit-selection.svg"
                        toolTipText: qsTr("Fit selection")
                        enabled: !!workspace.editingRange
                        onClicked: workspace.fitSelection()
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/play.svg"
                        toolTipText: qsTr("Preview selection range")
                        selected: workspace.previewSelection || workspace.previewMarkerId.length > 0
                        enabled: !!workspace.editingRange && !workspace.processing
                        onClicked: {
                            const wasRange = workspace.previewSelection || workspace.previewMarkerId.length > 0;
                            workspace.previewMarkerId = "";
                            workspace.previewSelection = !wasRange;
                        }
                    }
                    EchoButton {
                        text: "−"
                        compact: true
                        ghost: true
                        implicitWidth: Theme.compactControlHeight
                        font.pixelSize: 16
                        onClicked: workspace.zoomBy(1 / 1.3)
                        Accessible.name: qsTr("Zoom out")
                        ToolTip.visible: hovered
                        ToolTip.text: Accessible.name
                    }
                    EchoButton {
                        text: "+"
                        compact: true
                        ghost: true
                        implicitWidth: Theme.compactControlHeight
                        font.pixelSize: 16
                        onClicked: workspace.zoomBy(1.3)
                        Accessible.name: qsTr("Zoom in")
                        ToolTip.visible: hovered
                        ToolTip.text: Accessible.name
                    }
                }
            }
        }

        Rectangle {
            visible: inspectorColumn.visible
            Layout.fillHeight: true
            implicitWidth: 1
            color: Theme.border
        }
        ColumnLayout {
            id: inspectorColumn
            readonly property bool showClip: workspace.inspectorSpaceAvailable && workspace.inspectorVisible
                && !workspace.markersVisible && !workspace.mixerVisible
            readonly property bool showMarkers: workspace.inspectorSpaceAvailable && workspace.markersVisible
            readonly property bool showMixer: workspace.inspectorSpaceAvailable && workspace.mixerVisible
                && workspace.hasDocument
            visible: showClip || showMarkers || showMixer || workspace.videoReferenceHeight > 0
            Layout.fillWidth: false
            Layout.preferredWidth: Theme.editorInspectorWidth
            Layout.minimumWidth: Theme.editorInspectorWidth
            Layout.maximumWidth: Theme.editorInspectorWidth
            Layout.fillHeight: true
            spacing: 0

            Item {
                id: videoHost
                visible: workspace.videoReferenceHeight > 0
                Layout.fillWidth: true
                Layout.preferredHeight: workspace.videoReferenceHeight
            }
            SoundAssemblyInspector {
                id: clipInspector
                visible: inspectorColumn.showClip
                Layout.fillWidth: true
                Layout.fillHeight: true
                workspace: workspace
                renderController: workspace.deliveryController
                waveforms: assemblyWaveforms.waveforms
            }
            SoundAssemblyMarkers {
                id: markerInspector
                visible: inspectorColumn.showMarkers
                enabled: workspace.hasDocument && !workspace.processing
                Layout.fillWidth: true
                Layout.fillHeight: true
                workspace: workspace
            }
            AssemblyMixInspector {
                id: mixInspector
                visible: inspectorColumn.showMixer
                enabled: !workspace.processing
                Layout.fillWidth: true
                Layout.fillHeight: true
                workspace: workspace
            }
            Rectangle {
                visible: !inspectorColumn.showClip && !inspectorColumn.showMarkers && !inspectorColumn.showMixer
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: Theme.panelRaised
            }
        }
    }

    ColumnLayout {
        anchors.centerIn: parent
        width: Math.min(parent.width - 80, 440)
        visible: !workspace.hasDocument
        spacing: 12
        z: 20

        EchoIcon {
            Layout.alignment: Qt.AlignHCenter
            source: "qrc:/EchoDesktop/icons/assembly.svg"
            size: 34
            color: Theme.textDisabled
        }
        Text {
            Layout.fillWidth: true
            text: qsTr("Build a sound sequence or layered scene")
            color: Theme.textPrimary
            font.pixelSize: 18
            font.weight: Font.DemiBold
            horizontalAlignment: Text.AlignHCenter
        }
        Text {
            Layout.fillWidth: true
            text: workspace.independentMode
                ? qsTr("Choose Add sound to start a new arrangement from your project sources.")
                : qsTr("Select sounds in Audio Space, then choose Sequence or Layer. Existing assemblies remain available in the sidebar.")
            color: Theme.textSecondary
            font.pixelSize: Theme.fontBody
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
        }
    }

    AssemblyExportDialog { id:exportDialog; exporter:workspace.deliveryController }

    Dialog {
        id: reloadConfirmation
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(480, parent.width - 32)
        modal: true
        title: qsTr("Reload the latest project version?")
        standardButtons: Dialog.Cancel
        contentItem: ColumnLayout {
            Text {
                Layout.fillWidth: true
                text: qsTr("Reloading discards this unsaved draft and its undo history. Cancel keeps your edits here.")
                color: Theme.textPrimary
                font.pixelSize: Theme.fontBody
                wrapMode: Text.WordWrap
            }
            EchoButton {
                text: qsTr("Discard draft and reload")
                onClicked: reloadConfirmation.accept()
            }
        }
        onAccepted: workspace.reloadLatestRevision()
    }

    Popup {
        id: errorPopup
        parent: Overlay.overlay
        x: Math.round((parent.width - width) / 2)
        y: 18
        width: Math.min(620, parent.width - 32)
        height: errorContent.implicitHeight + 24
        visible: workspace.errorText.length > 0 || soundAssemblyController.errorText.length > 0 || workspace.noticeText.length > 0
        closePolicy: workspace.revisionConflict ? Popup.NoAutoClose : Popup.CloseOnEscape | Popup.CloseOnPressOutside

        background: Rectangle {
            radius: Theme.controlRadius
            color: workspace.errorText || soundAssemblyController.errorText ? Theme.warningSurface : Theme.accentSurface
            border.width: 1
            border.color: workspace.errorText || soundAssemblyController.errorText ? Theme.warningText : Theme.accentBorder
        }

        contentItem: ColumnLayout {
            id: errorContent
            Text {
                Layout.fillWidth: true
                text: workspace.errorText || soundAssemblyController.errorText || workspace.noticeText
                color: workspace.errorText || soundAssemblyController.errorText ? Theme.warningText : Theme.accentSelectionText
                font.pixelSize: Theme.fontBody
                wrapMode: Text.WordWrap
                horizontalAlignment: Text.AlignHCenter
            }
            EchoButton {
                Layout.alignment: Qt.AlignHCenter
                visible: workspace.revisionConflict
                text: qsTr("Reload latest version…")
                onClicked: reloadConfirmation.open()
            }
        }
    }

    Connections {
        target: backend
        function onAssetsChanged(): void {
            workspace.refreshLibraryAssets();
        }
    }
    Connections {
        target: workspace.deliveryController
        function onStateChanged(): void {
            if (workspace.deliveryController.errorText)
                workspace.presentError(workspace.deliveryController.errorText);
        }
    }
    Connections {
        target: soundAssemblyController
        function onStateChanged(): void {
            if (!workspace.pendingPreviewJson || workspace.transportBusy)
                return;
            const readyKey = workspace.pendingPreviewJson;
            workspace.pendingPreviewJson = "";
            if (!soundAssemblyController.hasPreview || soundAssemblyController.errorText)
                return;
            workspace.previewDocumentJson = readyKey;
            if (workspace.previewCurrent && workspace.visible) {
                workspace.playbackOwned = true;
                soundAssemblyController.playPreview(Math.round(workspace.previewStartMillis - workspace.previewRangeStart));
            } else
                workspace.stopPlayback();
        }
        function onMemorySaved(assemblyId): void {
            workspace.memorySavedNotice = true;
            errorTimer.restart();
        }
    }
    Timer {
        id: errorTimer
        interval: 5000
        onTriggered: {
            if (!workspace.revisionConflict) workspace.errorText = "";
            workspace.memorySavedNotice = false;
        }
    }

    Connections {
        target: backend
        function onSoundAssembliesChanged(): void {
            workspace.refreshAssemblies();
        }
    }

    Component.onCompleted: refreshAssemblies()
}
