//! Dedicated sound-adjustment workspace. It coordinates immutable-source
//! playback, draft audition, selection looping, and explicit publication;
//! timeline gestures and draft history remain in their semantic owners.

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQml.Models
import EchoDesktop

Rectangle {
    id: workspace

    required property var asset
    property var projectDocument: ({})
    property string projectClipId: ""
    property var projectSources: []
    property bool sourcePickerEnabled: true
    property bool waveWorkflowsAvailable: false
    property bool sourceRailVisible: true
    property bool inspectorVisible: true
    property bool inspectorSpaceAvailable: true
    property bool sourceVideoAvailable: false
    property bool sourceVideoShowing: false
    property real videoReferenceHeight: 0
    readonly property alias videoReferenceHost: videoHost
    readonly property bool hasSecondaryTool: spectralFocus || transcriptFocus || clickRepairFocus
    readonly property bool editingProjectClip: projectClipId.length > 0
    signal returnToProjectRequested()
    signal projectSourceRequested(string sourceId)
    signal importSourceRequested
    signal recordSourceRequested
    signal audioRepairRequested
    signal inspectorSpaceRequested
    signal sourceVideoRequested
    signal projectClipSaved(var revision)
    signal projectRevisionReloaded(var revision)
    signal sourceRevisionReloaded(var source)
    property bool projectRevisionConflict: false
    readonly property bool sourceRevisionConflict: !editingProjectClip && adjustmentDraft.revisionConflict
    property alias projectReloadDialog: projectReloadConfirmation
    signal showMaterialRequested(string assetId)
    property string acceptedNarrationId: ""

    // Draft saves and metadata refreshes leave the immutable waveform identity intact.
    readonly property string waveformSourceKey: visible && asset && asset.id && asset.pathStatus !== "missing"
        ? JSON.stringify([asset.id, asset.path, asset.pathStatus, asset.durationMillis, asset.assemblyRevisionId])
        : ""
    readonly property bool waveformPreparing: waveformSourceKey.length > 0 && editorWaveform.readyKey !== waveformSourceKey
    readonly property bool waveformDetailReady: waveformSourceKey.length > 0 && editorWaveform.readyKey === waveformSourceKey
        && editorWaveform.detailReady
    readonly property var waveformData: waveformSourceKey.length > 0 && editorWaveform.readyKey === waveformSourceKey
        ? editorWaveform.waveform : null
    readonly property bool waveformReady: waveformData !== null && waveformData !== undefined
    onWaveformSourceKeyChanged: editorWaveform.setSource(waveformSourceKey ? asset.id : "", waveformSourceKey)
    property string loadedPath: ""
    property string sourceIdentity: ""
    property string loadedBaseAdjustmentKey: ""
    property string loadedPlaybackKey: ""
    property int loadedSourceGain: 0
    readonly property int sourceGain: auditionOriginal ? 0 : adjustmentDraft.gainCentibels
    readonly property string playbackBaseKey: playbackBaseAdjustmentKey()
    readonly property string playbackKey: playbackAdjustmentKey()
    readonly property string loadedAdjustmentKey: loadedPlaybackKey ? loadedPlaybackKey + ":" + loadedSourceGain : ""
    property bool auditionOriginal: false
    property var processingRecipes: []
    property int processingRecipeModelRevision: 0
    property var processingHistory: []
    property int processingHistoryModelRevision: 0
    property string processingRecipeNotice: ""
    property string lastProcessingRecipeBatchId: ""
    property var renderedSpectralWorkingCopies: []
    property bool renderedSpectralEraseMode: false
    property bool transcriptFocus: false
    property bool clickRepairFocus: false
    property bool spectralFocus: false
    property string diagnosticMode: ""
    readonly property bool listeningToSourceBand: diagnosticMode==="source-band"
    property int noiseCaptureSequence: 0
    property string noiseCaptureIdentity: ""
    property var noiseCaptureSnapshot: null
    property bool noiseCaptureObsolete: false

    readonly property bool hasAsset: asset !== null && asset !== undefined
    readonly property bool dirty: adjustmentDraft.dirty
    readonly property bool canUndo: adjustmentDraft.canUndo
    readonly property bool canRedo: adjustmentDraft.canRedo
    readonly property alias spectralEditor: spectralView
    readonly property alias transcriptPanel: transcriptPanel
    readonly property alias clickRepairPanel: clickRepairPanel
    readonly property alias timeline: editorTimeline
    readonly property alias adjustment: adjustmentDraft

    color: Theme.panelRaised

    property alias memoryInfoDialog: memoryInfo
    MemoryInfoDialog { id: memoryInfo; catalogBackend: backend }
    property alias sourceDisclosureDialog: sourceDisclosure
    SourceDisclosureDialog { id: sourceDisclosure; catalogBackend: backend }
    function presentSourceDisclosure(): void {
        if (hasAsset) sourceDisclosure.present(asset, editorTimeline.hasTimeSelection ? editorTimeline.selectionStartMillis : 0, editorTimeline.hasTimeSelection ? editorTimeline.selectionEndMillis : 0);
    }

    function fileName(path: string): string {
        const normalized = path.replace(/\\/g, "/");
        return normalized.substring(normalized.lastIndexOf("/") + 1);
    }

    function formatDuration(millis: int): string {
        const safeMillis = Math.max(0, millis);
        const totalSeconds = Math.floor(safeMillis / 1000);
        const hours = Math.floor(totalSeconds / 3600);
        const minutes = Math.floor((totalSeconds % 3600) / 60);
        const seconds = totalSeconds % 60;
        const tenths = Math.floor((safeMillis % 1000) / 100);
        if (hours > 0) {
            return hours + ":" + String(minutes).padStart(2, "0") + ":" + String(seconds).padStart(2, "0") + "." + tenths;
        }
        return minutes + ":" + String(seconds).padStart(2, "0") + "." + tenths;
    }

    function technicalDetails(): string {
        if (!hasAsset)
            return "";
        const values = [];
        if (asset.codec.length > 0)
            values.push(asset.codec.toUpperCase());
        if (asset.sampleRate > 0) {
            values.push((asset.sampleRate / 1000).toFixed(asset.sampleRate % 1000 === 0 ? 0 : 1) + " kHz");
        }
        if (asset.channelCount > 0) {
            values.push(qsTr("%1 channels").arg(asset.channelCount));
        }
        values.push(formatDuration(asset.durationMillis));
        return values.join(" · ");
    }

    function activeRenderedSpectralWorkingCopy(): var {
        if (editingProjectClip) return null;
        for (let index = 0; index < renderedSpectralWorkingCopies.length; ++index) {
            const copy = renderedSpectralWorkingCopies[index];
            if (copy.enabled && copy.upstreamCurrent && copy.cachePath.length > 0)
                return copy;
        }
        return null;
    }

    function refreshSpectrogramPreview(): void {
        if (!visible || !spectralFocus || !hasAsset || asset.pathStatus === "missing") {
            spectrogramPreview.clear();
            return;
        }
        const copy=activeRenderedSpectralWorkingCopy();
        const path=renderedSpectralEraseMode && copy ? copy.cachePath : asset.path;
        const identity=asset.id+":"+path;
        spectrogramPreview.requestViewport(path,identity,
            Math.max(0,Math.floor(editorTimeline.viewStartRatio*adjustmentDraft.sourceDurationMillis)),
            Math.ceil(editorTimeline.viewEndRatio*adjustmentDraft.sourceDurationMillis),
            spectralView.lowHertz,spectralView.highHertz,spectralView.logarithmic,spectralView.windowFrames,spectralView.floorDecibels,0);
    }

    function auditionSpectralSelection(selection: var, bandOnly: bool): void {
        if(!hasAsset || !selection) return;
        if(bandOnly) {
            editorTimeline.loopSelection=false;
            player.playSpectralBand(asset.path,selection.startMillis,selection.endMillis,selection.lowHertz,selection.highHertz);
            diagnosticMode="source-band";
            loadedPath=asset.path; loadedBaseAdjustmentKey="source-band"; loadedPlaybackKey=playbackKey; loadedSourceGain=sourceGain;
        } else {
            auditionOriginal=false;
            editorTimeline.selectionStartMillis=Math.max(adjustmentDraft.trimStartMillis,selection.startMillis);
            editorTimeline.selectionEndMillis=Math.min(adjustmentDraft.trimEndMillis,selection.endMillis);
            if(editorTimeline.selectionStartMillis>=editorTimeline.selectionEndMillis) return;
            editorTimeline.hasTimeSelection=true;
            editorTimeline.loopSelection=true;
            playFrom(editorTimeline.selectionStartMillis);
        }
    }

    onSpectralFocusChanged: {
        if (spectralFocus) { transcriptFocus=false; clickRepairFocus=false; }
        else if (diagnosticMode === "source-band" || diagnosticMode === "noise-residue") {
            player.stop();
            diagnosticMode = "";
        }
        refreshSpectrogramPreview();
    }
    onTranscriptFocusChanged: { if (transcriptFocus) { spectralFocus=false; clickRepairFocus=false; } }
    onClickRepairFocusChanged: { if (clickRepairFocus) { spectralFocus=false; transcriptFocus=false; } }
    onVisibleChanged: {
        if(!visible) {noiseProfile.cancel(); noiseCaptureIdentity=""; if(diagnosticMode.length) player.stop();}
        refreshSpectrogramPreview();
    }

    function captureNoise(startMillis: int, endMillis: int): void {
        if(!hasAsset || asset.pathStatus==="missing" || renderedSpectralEraseMode) return;
        noiseCaptureObsolete=false;
        noiseCaptureIdentity=sourceIdentity+":"+(++noiseCaptureSequence);
        noiseCaptureSnapshot=adjustmentDraft.snapshot();
        noiseProfile.capture(asset.path,noiseCaptureIdentity,startMillis,endMillis);
    }

    function auditionNoise(residue: bool): void {
        const profile=adjustmentDraft.spectralRepair.noiseProfile;
        if(!hasAsset || !profile) return;
        if(!residue) { auditionOriginal=false; playFrom(defaultPlaybackStart()); return; }
        editorTimeline.loopSelection=false;
        player.playNoiseResidue(asset.path,adjustmentDraft.trimStartMillis,adjustmentDraft.trimEndMillis,profile);
        player.seek(defaultPlaybackStart());
        diagnosticMode="noise-residue";
        loadedPath=asset.path; loadedBaseAdjustmentKey="noise-residue"; loadedPlaybackKey=playbackKey; loadedSourceGain=sourceGain;
    }

    Connections {
        target: noiseProfile
        function onProfileReady(identity,profile): void {
            if(identity!==workspace.noiseCaptureIdentity || !workspace.visible) return;
            workspace.noiseCaptureIdentity="";
            if(!adjustmentDraft.sameSnapshot(workspace.noiseCaptureSnapshot,adjustmentDraft.snapshot())) {
                workspace.noiseCaptureObsolete=true; return;
            }
            adjustmentDraft.setNoiseProfile(profile);
        }
    }

    function playbackBaseAdjustmentKey(): string {
        const prefix = auditionOriginal ? "original" : "adjusted";
        return prefix + ":" + adjustmentDraft.trimStartMillis + ":" + adjustmentDraft.trimEndMillis + ":" + (auditionOriginal ? 0 : adjustmentDraft.fadeInMillis) + ":" + (auditionOriginal ? 0 : adjustmentDraft.fadeOutMillis) + ":" + (auditionOriginal ? 0 : adjustmentDraft.fadeInCurve) + ":" + (auditionOriginal ? 0 : adjustmentDraft.fadeOutCurve) + ":" + (auditionOriginal ? 0 : adjustmentDraft.lowCutHertz) + ":" + JSON.stringify(auditionOriginal ? ({ enabled: false, regions: [] }) : adjustmentDraft.spectralRepairValue());
    }

    function adjustmentKey(): string {
        return playbackKey + ":" + sourceGain;
    }

    function playbackAdjustmentKey(): string {
        return playbackBaseKey + ":" + JSON.stringify(auditionOriginal ? {
            enabled: false,
            dePlosiveEnabled: false,
            dePlosiveFrequencyHertz: 140,
            dePlosiveSensitivityPercent: 50,
            dePlosiveReductionCentibels: 1200,
            dePlosiveReleaseMillis: 160,
            noiseEnabled: false,
            noiseReductionCentibels: 900,
            noiseSensitivityPercent: 50,
            noiseSmoothingMillis: 240,
            deEsserEnabled: false,
            deEsserFrequencyHertz: 6500,
            deEsserThresholdCentibels: -2400,
            deEsserReductionCentibels: 600
        } : adjustmentDraft.restorationValue()) + ":" + JSON.stringify(auditionOriginal ? {
            enabled: false,
            fundamentalHertz: 50,
            harmonicCount: 4,
            qualityTenths: 300,
            depthCentibels: 2400
        } : adjustmentDraft.deHumValue()) + ":" + JSON.stringify(auditionOriginal ? {
            enabled: false,
            sensitivityPercent: 50,
            maximumClickMicroseconds: 1000,
            repairPercent: 100
        } : adjustmentDraft.deClickValue()) + ":" + JSON.stringify(auditionOriginal ? {
            enabled: false,
            invertLeft: false,
            invertRight: false,
            swapChannels: false,
            monoFoldDown: false,
            balancePercent: 0
        } : adjustmentDraft.channelRepairValue()) + ":" + (auditionOriginal ? false : adjustmentDraft.equalizerEnabled) + ":" + JSON.stringify(auditionOriginal ? adjustmentDraft.defaultEqualizerBands() : adjustmentDraft.equalizerBands) + ":" + (auditionOriginal ? false : adjustmentDraft.compressorEnabled) + ":" + (auditionOriginal ? -1800 : adjustmentDraft.compressorThresholdCentibels) + ":" + (auditionOriginal ? 30 : adjustmentDraft.compressorRatioTenths) + ":" + (auditionOriginal ? 10 : adjustmentDraft.compressorAttackMillis) + ":" + (auditionOriginal ? 120 : adjustmentDraft.compressorReleaseMillis) + ":" + (auditionOriginal ? 0 : adjustmentDraft.compressorMakeupCentibels) + ":" + JSON.stringify(auditionOriginal ? {
            enabled: false,
            mixPercent: 18,
            preDelayMillis: 20,
            decayMillis: 1800,
            sizePercent: 55,
            dampingPercent: 45,
            lowCutHertz: 120,
            highCutHertz: 10000
        } : adjustmentDraft.reverbValue()) + ":" + (auditionOriginal ? false : adjustmentDraft.limiterEnabled) + ":" + (auditionOriginal ? -100 : adjustmentDraft.limiterCeilingCentibels) + ":" + (auditionOriginal ? 100 : adjustmentDraft.limiterReleaseMillis) + ":" + JSON.stringify(auditionOriginal ? adjustmentDraft.defaultEffectChain() : adjustmentDraft.effectChain) + ":" + JSON.stringify(auditionOriginal ? adjustmentDraft.defaultEditSegments(adjustmentDraft.trimStartMillis, adjustmentDraft.trimEndMillis) : adjustmentDraft.editSegments) + ":" + JSON.stringify(auditionOriginal ? [] : adjustmentDraft.effectMasks) + ":" + JSON.stringify(auditionOriginal ? adjustmentDraft.creativeVfxForOriginal() : adjustmentDraft.creativeVfxValue());
    }

    function refreshAsset(): void {
        if (!asset || !asset.id || asset.pathStatus === "missing") {
            renderedSpectralWorkingCopies = [];
            spectrogramPreview.clear();
            return;
        }
        renderedSpectralWorkingCopies = editingProjectClip ? [] : backend.renderedSpectralWorkingCopies(asset.id);
        refreshSpectrogramPreview();
    }

    function playFrom(millis: int): void {
        if (!asset || asset.pathStatus === "missing")
            return;
        diagnosticMode="";
        const start = Math.max(adjustmentDraft.trimStartMillis, Math.min(millis, adjustmentDraft.trimEndMillis));
        player.playAdjusted(asset.path, adjustmentDraft.trimStartMillis, adjustmentDraft.trimEndMillis, auditionOriginal ? 0 : adjustmentDraft.fadeInMillis, auditionOriginal ? 0 : adjustmentDraft.fadeOutMillis, auditionOriginal ? 0 : adjustmentDraft.fadeInCurve, auditionOriginal ? 0 : adjustmentDraft.fadeOutCurve, auditionOriginal ? 0 : adjustmentDraft.gainCentibels, auditionOriginal ? 0 : adjustmentDraft.lowCutHertz, auditionOriginal ? {
            enabled: false,
            dePlosiveEnabled: false,
            dePlosiveFrequencyHertz: 140,
            dePlosiveSensitivityPercent: 50,
            dePlosiveReductionCentibels: 1200,
            dePlosiveReleaseMillis: 160,
            noiseEnabled: false,
            noiseReductionCentibels: 900,
            noiseSensitivityPercent: 50,
            noiseSmoothingMillis: 240,
            deEsserEnabled: false,
            deEsserFrequencyHertz: 6500,
            deEsserThresholdCentibels: -2400,
            deEsserReductionCentibels: 600
        } : adjustmentDraft.restorationValue(), auditionOriginal ? {
            enabled: false,
            fundamentalHertz: 50,
            harmonicCount: 4,
            qualityTenths: 300,
            depthCentibels: 2400
        } : adjustmentDraft.deHumValue(), auditionOriginal ? {
            enabled: false,
            sensitivityPercent: 50,
            maximumClickMicroseconds: 1000,
            repairPercent: 100
        } : adjustmentDraft.deClickValue(), auditionOriginal ? {
            enabled: false,
            invertLeft: false,
            invertRight: false,
            swapChannels: false,
            monoFoldDown: false,
            balancePercent: 0
        } : adjustmentDraft.channelRepairValue(), auditionOriginal ? false : adjustmentDraft.equalizerEnabled, auditionOriginal ? adjustmentDraft.defaultEqualizerBands() : adjustmentDraft.equalizerBands, auditionOriginal ? false : adjustmentDraft.compressorEnabled, auditionOriginal ? -1800 : adjustmentDraft.compressorThresholdCentibels, auditionOriginal ? 30 : adjustmentDraft.compressorRatioTenths, auditionOriginal ? 10 : adjustmentDraft.compressorAttackMillis, auditionOriginal ? 120 : adjustmentDraft.compressorReleaseMillis, auditionOriginal ? 0 : adjustmentDraft.compressorMakeupCentibels, auditionOriginal ? {
            enabled: false,
            mixPercent: 18,
            preDelayMillis: 20,
            decayMillis: 1800,
            sizePercent: 55,
            dampingPercent: 45,
            lowCutHertz: 120,
            highCutHertz: 10000
        } : adjustmentDraft.reverbValue(), auditionOriginal ? false : adjustmentDraft.limiterEnabled, auditionOriginal ? -100 : adjustmentDraft.limiterCeilingCentibels, auditionOriginal ? 100 : adjustmentDraft.limiterReleaseMillis, auditionOriginal ? adjustmentDraft.defaultEffectChain() : adjustmentDraft.effectChain, auditionOriginal ? adjustmentDraft.defaultEditSegments(adjustmentDraft.trimStartMillis, adjustmentDraft.trimEndMillis) : adjustmentDraft.editSegments, auditionOriginal ? [] : adjustmentDraft.effectMasks, auditionOriginal ? adjustmentDraft.creativeVfxForOriginal() : adjustmentDraft.creativeVfxValue(), auditionOriginal ? ({ enabled: false, regions: [] }) : adjustmentDraft.spectralRepairValue(), start > adjustmentDraft.trimStartMillis ? start : 0);
        loadedPath = asset.path;
        loadedBaseAdjustmentKey = playbackBaseKey;
        loadedPlaybackKey = playbackKey;
        loadedSourceGain = sourceGain;
    }

    function ownsActivePlayback(): bool {
        return player.active && hasAsset && loadedPath === asset.path && loadedPlaybackKey === playbackKey
            && loadedSourceGain === sourceGain;
    }

    function previewSourceGain(): void {
        if (!auditionOriginal && diagnosticMode.length === 0 && hasAsset && player.playing
            && loadedPath === asset.path && loadedBaseAdjustmentKey === playbackBaseKey
            && player.updateSourceGain(sourceGain)) {
            loadedSourceGain = sourceGain;
        }
    }

    function seekOrLoad(millis: int): void {
        if (!hasAsset)
            return;
        if (!ownsActivePlayback()) {
            playFrom(millis);
        } else {
            player.seek(Math.max(adjustmentDraft.trimStartMillis, Math.min(millis, adjustmentDraft.trimEndMillis)));
        }
    }

    function defaultPlaybackStart(): int {
        return editorTimeline.hasTimeSelection ? editorTimeline.selectionStartMillis : adjustmentDraft.trimStartMillis;
    }

    function openEffectCatalog(): void {
        if (!hasAsset || asset.pathStatus === "missing")
            return;
        spectralFocus = false;
        transcriptFocus = false;
        clickRepairFocus = false;
        inspectorVisible = true;
        if (!inspectorSpaceAvailable)
            inspectorSpaceRequested();
        adjustmentEditor.openEffectCatalog(sourceEffectsButton);
    }

    function scheduleEffectsPreview(): void {
        if (auditionOriginal || !player.active || !hasAsset || loadedPath !== asset.path || loadedBaseAdjustmentKey !== playbackBaseKey) {
            return;
        }
        effectsPreviewTimer.restart();
    }

    function togglePlayback(): void {
        if (!hasAsset || asset.pathStatus === "missing")
            return;
        if (diagnosticMode.length>0 || !ownsActivePlayback()) {
            const start = player.paused && loadedPath === asset.path ? player.position : defaultPlaybackStart();
            playFrom(start);
        } else {
            player.togglePause();
        }
    }

    function setOriginalAudition(enabled: bool): void {
        if (auditionOriginal === enabled)
            return;
        const resumeAt = loadedPath === (hasAsset ? asset.path : "") ? player.position : defaultPlaybackStart();
        const wasLoaded = ownsActivePlayback();
        auditionOriginal = enabled;
        // A paused comparison changes the next audition, without briefly starting
        // the device. Play will rebuild at the paused source position if needed.
        if (wasLoaded && !player.paused)
            playFrom(resumeAt);
    }

    function undo(): void {
        adjustmentDraft.undo();
    }

    function redo(): void {
        adjustmentDraft.redo();
    }

    function save(): void {
        adjustmentDraft.save();
    }

    function refreshProcessingRecipes(): void {
        processingRecipes = backend.listProcessingRecipes();
        processingRecipeModelRevision += 1;
    }

    function presentSaveProcessingRecipe(): void {
        const baseName = fileName(asset.path).replace(/\.[^.]+$/, "");
        processingRecipeSaveDialog.suggestedName = baseName;
        processingRecipeSaveDialog.present();
    }

    function presentApplyProcessingRecipe(): void {
        if (editingProjectClip) return;
        refreshProcessingRecipes();
        processingRecipeApplyDialog.recipeModel = processingRecipes;
        processingRecipeApplyDialog.modelRevision = processingRecipeModelRevision;
        processingRecipeApplyDialog.selectedRecipeId = processingRecipes.length > 0 ? processingRecipes[0].id : "";
        processingRecipeApplyDialog.mergeMode = "merge";
        processingRecipeApplyDialog.targetIds = [asset.id];
        processingRecipeApplyDialog.targetLabel = "";
        processingRecipeApplyDialog.present();
    }

    function presentProcessingRecipeManager(): void {
        refreshProcessingRecipeManager("");
        processingRecipeManagerDialog.sourceAssetId = hasAsset ? asset.id : "";
        processingRecipeManagerDialog.sourceLabel = hasAsset ? fileName(asset.path) : "";
        processingRecipeManagerDialog.canUpdateFromSource = hasAsset && !dirty && Number(asset.adjustmentRevision || 0) > 0;
        processingRecipeManagerDialog.present();
    }

    function refreshProcessingRecipeManager(preferredId: string): void {
        refreshProcessingRecipes();
        processingRecipeManagerDialog.recipeModel = processingRecipes;
        processingRecipeManagerDialog.modelRevision = processingRecipeModelRevision;
        const stillExists = processingRecipes.some(recipe => recipe.id === preferredId);
        processingRecipeManagerDialog.selectedRecipeId = stillExists ? preferredId : processingRecipes.length > 0 ? processingRecipes[0].id : "";
    }

    function refreshProcessingHistory(): void {
        processingHistory = backend.listProcessingRecipeHistory();
        processingHistoryModelRevision += 1;
    }

    function presentProcessingHistory(): void {
        refreshProcessingHistory();
        processingHistoryDialog.present();
    }

    function revertLastProcessingRecipeApplication(): void {
        if (lastProcessingRecipeBatchId.length === 0)
            return;
        revertProcessingRecipeBatch(lastProcessingRecipeBatchId);
    }

    function revertProcessingRecipeBatch(batchId: string): void {
        if (batchId.length === 0)
            return;
        const receipt = backend.revertProcessingRecipeApplication(batchId);
        if (!receipt || !receipt.revertId) {
            showProcessingRecipeNotice(qsTr("The processing recipe application could not be undone."));
        } else {
            if (lastProcessingRecipeBatchId === batchId)
                lastProcessingRecipeBatchId = "";
            showProcessingRecipeNotice(qsTr("%1 restored · %2 conflicts · %3 failed").arg(receipt.restoredCount).arg(receipt.conflictCount).arg(receipt.failedCount));
        }
        refreshProcessingHistory();
    }

    function showProcessingRecipeNotice(message: string): void {
        processingRecipeNotice = message;
        processingRecipeNoticePopup.open();
        processingRecipeNoticeTimer.restart();
    }

    function debugNudgeEqualizer(): void {
        const band = adjustmentDraft.equalizerBands[2];
        const next = band.gainCentibels >= 1100 ? band.gainCentibels - 100 : band.gainCentibels + 100;
        adjustmentDraft.setEqualizerBand(2, true, band.filterKind, band.frequencyHertz, band.qHundredths, next);
    }

    function debugEnableCompressor(): void {
        adjustmentDraft.setCompressorEnabled(true);
        adjustmentDraft.setCompressorParameter("threshold", -4000);
    }

    function debugAnalyzeOutput(): void {
        adjustmentEditor.analyzeOutput();
    }

    function openExport(): void {
        if (editingProjectClip) return;
        exportDialog.present();
    }

    property alias exportDialog: exportDialog

    function debugExport(destination: url, options): void {
        exportDialog.debugExport(destination, options);
    }

    function reloadSavedSource(): bool {
        const assetId = workspace.asset ? workspace.asset.id : "";
        // Read first. Broadcasting assetsChanged here can change selection and
        // destroy this draft before an unavailable-source failure is discovered.
        const latest = backend.listAssets().find(value => value.id === assetId);
        if (!latest || latest.pathStatus === "missing") {
            workspace.showProcessingRecipeNotice(qsTr("The saved sound is unavailable. Your edits are still here."));
            return false;
        }
        player.stop();
        workspace.sourceRevisionReloaded(latest);
        adjustmentDraft.resetFromAsset();
        processingRecipeNoticePopup.close();
        return true;
    }

    function synchronizeSource(): void {
        // assetChanged can arrive before the derived hasAsset binding updates.
        // Read the changed value directly, including when filtering clears selection.
        const current = asset;
        const key=current ? JSON.stringify([current.id,current.path,current.pathStatus,current.durationMillis,backend.independentEditing === true ? 0 : current.adjustmentRevision,projectClipId]) : "";
        if(key===sourceIdentity) return;
        sourceIdentity=key;
        spectrogramPreview.clear();
        if (projectRevisionConflict) processingRecipeNoticePopup.close();
        projectRevisionConflict=false;
        acceptedNarrationId="";
        noiseProfile.cancel(); noiseCaptureIdentity=""; noiseCaptureObsolete=false;
        player.stop();
        loudnessAnalyzer.cancel();
        renderExporter.cancel();
        renderedSpectralWorkingCopy.cancel();
        renderedSpectralEraseMode = false;
        diagnosticMode = "";
        spectralView.resetSelection();
        auditionOriginal = false;
        loadedPath = "";
        loadedBaseAdjustmentKey = "";
        loadedPlaybackKey = "";
        Qt.callLater(refreshAsset);
    }

    onAssetChanged: synchronizeSource()
    onProjectClipIdChanged: synchronizeSource()

    Component.onCompleted: refreshProcessingRecipes()

    Connections {
        target: backend

        function onAssetsChanged(): void {
            if (backend.independentEditing === true && adjustmentDraft.dirty) return;
            workspace.refreshAsset();
        }
        function onProjectClipSaved(revision): void {
            if (workspace.editingProjectClip) {
                workspace.projectRevisionConflict = false;
                processingRecipeNoticePopup.close();
                workspace.projectDocument = revision;
                workspace.projectClipSaved(revision);
            }
        }
        function onProjectClipSaveConflicted(): void {
            if (workspace.editingProjectClip) workspace.projectRevisionConflict = true;
        }
        function onAssetAdjustmentSaved(assetId, revision): void {
            if (!workspace.editingProjectClip && workspace.hasAsset && workspace.asset.id === assetId && adjustmentDraft.publishing)
                adjustmentDraft.acknowledgeSavedRevision(revision);
        }
        function onAssetAdjustmentSaveConflicted(assetId): void {
            if (!workspace.editingProjectClip && workspace.hasAsset && workspace.asset.id === assetId)
                adjustmentDraft.saveConflicted = true;
        }
        function onAdjustmentSaveFailed(message): void { workspace.showProcessingRecipeNotice(message); }
        function onProcessingRecipesChanged(): void {
            workspace.refreshProcessingRecipes();
        }
    }

    Connections {
        target: renderedSpectralWorkingCopy

        function onStateChanged(): void {
            if (workspace.hasAsset && renderedSpectralWorkingCopy.hasResult) {
                workspace.renderedSpectralWorkingCopies = backend.renderedSpectralWorkingCopies(workspace.asset.id);
                workspace.refreshSpectrogramPreview();
            }
        }
    }

    SoundAdjustmentDraft {
        id: adjustmentDraft
        retainHistoryOnSave: backend.independentEditing === true

        asset: workspace.asset

        onSaveRequested: function (startMillis, endMillis, fadeIn, fadeOut, fadeInCurve, fadeOutCurve, gain, lowCut, restorationEnabled, dePlosiveEnabled, dePlosiveFrequency, dePlosiveSensitivity, dePlosiveReduction, dePlosiveRelease, noiseEnabled, noiseReduction, noiseSensitivity, noiseSmoothing, deEsserEnabled, deEsserFrequency, deEsserThreshold, deEsserReduction, deHumEnabled, deHumFundamental, deHumHarmonicCount, deHumQuality, deHumDepth, deClickEnabled, deClickSensitivity, deClickMaximumClick, deClickRepair, channelRepairEnabled, channelRepairInvertLeft, channelRepairInvertRight, channelRepairSwapChannels, channelRepairMonoFoldDown, channelRepairBalance, equalizerEnabled, equalizerBands, compressorEnabled, compressorThreshold, compressorRatio, compressorAttack, compressorRelease, compressorMakeup, reverbCharacter, reverbEnabled, reverbMix, reverbPreDelay, reverbDecay, reverbSize, reverbDamping, reverbLowCut, reverbHighCut, limiterEnabled, limiterCeiling, limiterRelease, effectChain, editSegments, effectMasks, creativeVfx, spectralRepair, space) {
            if (backend.setAssetAdjustment(workspace.asset.id, startMillis, endMillis, fadeIn, fadeOut, fadeInCurve, fadeOutCurve, gain, lowCut, restorationEnabled, dePlosiveEnabled, dePlosiveFrequency, dePlosiveSensitivity, dePlosiveReduction, dePlosiveRelease, noiseEnabled, noiseReduction, noiseSensitivity, noiseSmoothing, deEsserEnabled, deEsserFrequency, deEsserThreshold, deEsserReduction, deHumEnabled, deHumFundamental, deHumHarmonicCount, deHumQuality, deHumDepth, deClickEnabled, deClickSensitivity, deClickMaximumClick, deClickRepair, channelRepairEnabled, channelRepairInvertLeft, channelRepairInvertRight, channelRepairSwapChannels, channelRepairMonoFoldDown, channelRepairBalance, equalizerEnabled, equalizerBands, compressorEnabled, compressorThreshold, compressorRatio, compressorAttack, compressorRelease, compressorMakeup, reverbCharacter, reverbEnabled, reverbMix, reverbPreDelay, reverbDecay, reverbSize, reverbDamping, reverbLowCut, reverbHighCut, limiterEnabled, limiterCeiling, limiterRelease, effectChain, editSegments, effectMasks, creativeVfx, spectralRepair, space, workspace.projectDocument, workspace.projectClipId, adjustmentDraft.baseAdjustmentRevision)) {
                if (workspace.editingProjectClip) adjustmentDraft.markSaved();
                else if (!adjustmentDraft.markSourceSaved()) {
                    adjustmentDraft.saveConflicted = true;
                    workspace.showProcessingRecipeNotice(qsTr("This sound changed elsewhere. Your edits are still here; reload the saved sound to continue."));
                }
                workspace.auditionOriginal = false;
            }
        }
    }

    SoundExportDialog {
        id: exportDialog
        asset: workspace.asset
        draft: adjustmentDraft
        exporter: renderExporter
        renderedWorkingCopy: workspace.activeRenderedSpectralWorkingCopy()
        onSaveRequested: workspace.save()
    }

    Connections {
        target: adjustmentDraft

        function onGainCentibelsChanged(): void {
            workspace.previewSourceGain();
        }
        function onEqualizerBandsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onEqualizerEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onRestorationEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDePlosiveEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onSpectralRepairChanged(): void {
            if(workspace.hasAsset && workspace.loadedPath===workspace.asset.path && (!workspace.auditionOriginal || workspace.diagnosticMode.length>0)) {
                player.stop(); workspace.loadedPlaybackKey="";
            }
        }
        function onDePlosiveFrequencyHertzChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDePlosiveSensitivityPercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDePlosiveReductionCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDePlosiveReleaseMillisChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onNoiseReductionEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onNoiseReductionCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onNoiseReductionSensitivityPercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onNoiseReductionSmoothingMillisChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeEsserEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeEsserFrequencyHertzChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeEsserThresholdCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeEsserReductionCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeHumEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeHumFundamentalHertzChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeHumHarmonicCountChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeHumQualityTenthsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeHumDepthCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeClickEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeClickSensitivityPercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeClickMaximumClickMicrosecondsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onDeClickRepairPercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onChannelRepairEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onChannelRepairInvertLeftChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onChannelRepairInvertRightChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onChannelRepairSwapChannelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onChannelRepairMonoFoldDownChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onChannelRepairBalancePercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onCompressorEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onCompressorThresholdCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onCompressorRatioTenthsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onCompressorAttackMillisChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onCompressorReleaseMillisChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onCompressorMakeupCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbMixPercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbPreDelayMillisChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbDecayMillisChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbSizePercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbDampingPercentChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbLowCutHertzChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onReverbHighCutHertzChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onLimiterEnabledChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onLimiterCeilingCentibelsChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onLimiterReleaseMillisChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onCreativeVfxChanged(): void {
            workspace.scheduleEffectsPreview();
        }
        function onEffectChainChanged(): void {
            if (workspace.auditionOriginal || !player.active || !workspace.hasAsset || workspace.loadedPath !== workspace.asset.path)
                return;
            const resumeAt = player.position;
            Qt.callLater(function () {
                if (player.active) workspace.playFrom(resumeAt);
            });
        }
        function onEditSegmentsChanged(): void {
            if (workspace.auditionOriginal || !player.active || !workspace.hasAsset || workspace.loadedPath !== workspace.asset.path)
                return;
            const resumeAt = player.position;
            Qt.callLater(function () {
                if (player.active) workspace.playFrom(resumeAt);
            });
        }
        function onEffectMasksChanged(): void {
            if (workspace.auditionOriginal || !player.active || !workspace.hasAsset || workspace.loadedPath !== workspace.asset.path)
                return;
            const resumeAt = player.position;
            Qt.callLater(function () {
                if (player.active) workspace.playFrom(resumeAt);
            });
        }
    }

    Timer {
        id: effectsPreviewTimer

        interval: 16
        repeat: false
        onTriggered: {
            if (workspace.auditionOriginal || !player.active || !workspace.hasAsset || workspace.loadedPath !== workspace.asset.path || workspace.loadedBaseAdjustmentKey !== workspace.playbackBaseKey) {
                return;
            }
            const equalizerUpdated = player.updateEqualizer(adjustmentDraft.equalizerEnabled, adjustmentDraft.equalizerBands);
            const restorationUpdated = player.updateRestoration(adjustmentDraft.restorationValue());
            const deHumUpdated = player.updateDeHum(adjustmentDraft.deHumValue());
            const deClickUpdated = player.updateDeClick(adjustmentDraft.deClickValue());
            const channelRepairUpdated = player.updateChannelRepair(adjustmentDraft.channelRepairValue());
            const compressorUpdated = player.updateCompressor(adjustmentDraft.compressorEnabled, adjustmentDraft.compressorThresholdCentibels, adjustmentDraft.compressorRatioTenths, adjustmentDraft.compressorAttackMillis, adjustmentDraft.compressorReleaseMillis, adjustmentDraft.compressorMakeupCentibels);
            const limiterUpdated = player.updateLimiter(adjustmentDraft.limiterEnabled, adjustmentDraft.limiterCeilingCentibels, adjustmentDraft.limiterReleaseMillis);
            const reverbUpdated = player.updateReverb(adjustmentDraft.reverbValue());
            const creativeVfxUpdated = player.updateCreativeVfx(adjustmentDraft.creativeVfxValue());
            if (restorationUpdated && deHumUpdated && deClickUpdated && channelRepairUpdated && equalizerUpdated && compressorUpdated && reverbUpdated && limiterUpdated && creativeVfxUpdated) {
                workspace.loadedPlaybackKey = workspace.playbackKey;
            }
        }
    }

    Timer {
        interval: 40
        repeat: true
        running: workspace.diagnosticMode.length===0 && workspace.hasAsset && player.playing && editorTimeline.loopSelection && editorTimeline.hasTimeSelection && workspace.loadedPath === workspace.asset.path
        onTriggered: {
            if (player.position >= editorTimeline.selectionEndMillis - 40) {
                player.seek(editorTimeline.selectionStartMillis);
            }
        }
    }

    ColumnLayout {
        anchors.centerIn: parent
        width: Math.min(parent.width - 80, 420)
        spacing: 12
        visible: !workspace.hasAsset

        Rectangle {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 72
            Layout.preferredHeight: 72
            radius: 24
            color: Theme.surfaceSubtle

            EchoIcon {
                anchors.centerIn: parent
                source: "qrc:/EchoDesktop/icons/edit.svg"
                size: 30
                color: Theme.textDisabled
            }
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("Select a sound in Audio Space")
            color: Theme.textPrimary
            font.pixelSize: 20
            font.bold: true
            horizontalAlignment: Text.AlignHCenter
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("Choose a sound before opening adjustments.")
            color: Theme.textSecondary
            font.pixelSize: Theme.fontBody
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
        }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0
        visible: workspace.hasAsset

        WaveSourceRail {
            id: sourceRail
            visible: workspace.waveWorkflowsAvailable && workspace.sourceRailVisible && !workspace.editingProjectClip
            Layout.preferredWidth: Theme.editorRailWidth
            Layout.fillHeight: true
            enabled: workspace.sourcePickerEnabled
            sources: workspace.projectSources
            selectedSourceId: workspace.hasAsset ? workspace.asset.id : ""
            onSourceRequested: sourceId => workspace.projectSourceRequested(sourceId)
            onImportRequested: workspace.importSourceRequested()
            onRecordRequested: workspace.recordSourceRequested()
            onGenerateRequested: anchor => generationMenu.popup(anchor, 0, anchor.height)
        }
        Rectangle {
            visible: sourceRail.visible
            Layout.fillHeight: true
            implicitWidth: 1
            color: Theme.border
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.workbenchBarHeight
                color: Theme.chrome

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spaceMd
                    anchors.rightMargin: Theme.spaceMd
                    spacing: 6

                    EchoIconButton {
                        objectName: "toggleWaveSources"
                        visible: workspace.waveWorkflowsAvailable && !workspace.editingProjectClip
                        source: "qrc:/EchoDesktop/icons/panel-left.svg"
                        toolTipText: workspace.sourceRailVisible ? qsTr("Hide sources") : qsTr("Show sources")
                        focusPolicy: Qt.TabFocus
                        selected: workspace.sourceRailVisible
                        onClicked: workspace.sourceRailVisible = !workspace.sourceRailVisible
                    }
                    EchoButton {
                        visible: workspace.editingProjectClip
                        text: qsTr("Back to project")
                        ghost: true
                        implicitHeight: Theme.compactControlHeight
                        ToolTip.visible: hovered
                        ToolTip.text: backend.independentEditing === true
                            ? qsTr("Editing this clip. The project source stays unchanged.")
                            : qsTr("Editing this project clip. Its source memory stays unchanged.")
                        onClicked: workspace.returnToProjectRequested()
                    }
                    EchoComboBox {
                        id: projectSourcesBox
                        objectName: "editorProjectSources"
                        visible: workspace.waveWorkflowsAvailable && !workspace.sourceRailVisible
                            && !workspace.editingProjectClip && workspace.projectSources.length > 1
                        Layout.preferredWidth: 142
                        Layout.preferredHeight: Theme.compactControlHeight
                        popupMinimumWidth: 210
                        Accessible.name: qsTr("Project sources")
                        model: workspace.projectSources.map(source => SoundSemantics.sourceTitle(source))
                        selectionIndex: workspace.projectSources.findIndex(source => !!workspace.asset && source.id === workspace.asset.id)
                        enabled: workspace.sourcePickerEnabled
                        onActivated: index => workspace.projectSourceRequested(workspace.projectSources[index].id)
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Text {
                            Layout.fillWidth: true
                            visible: !projectSourcesBox.visible
                            text: SoundSemantics.sourceTitle(workspace.asset)
                            textFormat: Text.PlainText
                            color: Theme.textPrimary
                            font.pixelSize: Theme.fontReading
                            font.weight: Font.DemiBold
                            renderType: Theme.controlTextRenderType
                            elide: Text.ElideMiddle
                        }
                        Text {
                            Layout.fillWidth: true
                            text: workspace.diagnosticMode.length > 0 && player.active
                                ? (workspace.listeningToSourceBand ? qsTr("Listening to original frequency band") : qsTr("Listening to removed noise"))
                                : workspace.technicalDetails()
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSection
                            renderType: Theme.controlTextRenderType
                            elide: Text.ElideRight
                        }
                    }

                    EchoIconButton {
                        objectName: "waveSourceVideoReference"
                        visible: workspace.sourceVideoAvailable
                        selected: workspace.sourceVideoShowing
                        source: "qrc:/EchoDesktop/icons/filmstrip.svg"
                        text: qsTr("Video reference")
                        showLabel: parent.width >= 640
                        accessibleName: toolTipText
                        toolTipText: selected ? qsTr("Hide video reference") : qsTr("Use this video as reference")
                        focusPolicy: Qt.TabFocus
                        onClicked: workspace.sourceVideoRequested()
                    }

                    EchoSegmentedControl {
                        model: [qsTr("Waveform"), qsTr("Spectral repair"), qsTr("Transcript"), qsTr("Click repair")]
                        currentIndex: workspace.clickRepairFocus ? 3 : workspace.transcriptFocus ? 2 : workspace.spectralFocus ? 1 : 0
                        onActivated: index => {
                            workspace.spectralFocus = index === 1;
                            workspace.transcriptFocus = index === 2;
                            workspace.clickRepairFocus = index === 3;
                        }
                    }

                    EchoIconButton {
                        visible: backend.independentEditing !== true
                        objectName: "editorMemoryInfo"
                        source: "qrc:/EchoDesktop/icons/memory-info.svg"
                        toolTipText: qsTr("Memory information")
                        enabled: workspace.hasAsset
                        onClicked: memoryInfo.present(workspace.asset.id, false,
                            editorTimeline.hasTimeSelection ? editorTimeline.selectionStartMillis : Math.min(Math.max(0, workspace.ownsActivePlayback() ? player.position : adjustmentDraft.trimStartMillis), Math.max(0, workspace.asset.durationMillis - 1)),
                            editorTimeline.hasTimeSelection ? editorTimeline.selectionEndMillis : -1)
                    }
                    SourceDisclosureBadge {
                        objectName: "editorSourceDisclosure"
                        asset: workspace.asset
                        editable: workspace.hasAsset
                        onActivated: workspace.presentSourceDisclosure()
                    }
                    EchoIconButton {
                        objectName: "audioRepairButton"
                        visible: workspace.waveWorkflowsAvailable
                        source: "qrc:/EchoDesktop/icons/dynamics.svg"
                        toolTipText: qsTr("AI audio repair")
                        enabled: workspace.sourcePickerEnabled && workspace.hasAsset
                        onClicked: workspace.audioRepairRequested()
                    }
                    EchoIconButton {
                        id: sourceEffectsButton
                        objectName: "waveSourceEffects"
                        source: "qrc:/EchoDesktop/icons/equalizer.svg"
                        text: qsTr("Effects")
                        showLabel: workspace.width >= 900
                        toolTipText: qsTr("Add effect")
                        focusPolicy: Qt.TabFocus
                        enabled: workspace.hasAsset && workspace.asset.pathStatus !== "missing"
                        onClicked: workspace.openEffectCatalog()
                    }
                    EchoIconButton {
                        id: sourceActionsButton
                        objectName: "waveSourceActions"
                        source: "qrc:/EchoDesktop/icons/more-horizontal.svg"
                        toolTipText: qsTr("Source actions")
                        focusPolicy: Qt.TabFocus
                        selected: sourceActions.visible
                        onClicked: sourceActions.popupBelow(sourceActionsButton, true)
                    }
                    EchoIconButton {
                        objectName: "expandWaveformHeight"
                        visible: !workspace.hasSecondaryTool
                        enabled: waveformSplit.expandedHeight > waveformSplit.defaultWaveformHeight
                        source: "qrc:/EchoDesktop/icons/waveform-height.svg"
                        selected: waveformSplit.waveformExpanded
                        toolTipText: selected ? qsTr("Reset waveform height") : qsTr("Expand waveform vertically")
                        focusPolicy: Qt.TabFocus
                        onClicked: waveformSplit.toggleWaveformHeight()
                    }
                    EchoIconButton {
                        objectName: "waveInspectorButton"
                        visible: !workspace.hasSecondaryTool
                        source: "qrc:/EchoDesktop/icons/tune.svg"
                        toolTipText: qsTr("Show inspector")
                        selected: workspace.inspectorSpaceAvailable && workspace.inspectorVisible
                        onClicked: {
                            if (workspace.inspectorSpaceAvailable) {
                                workspace.inspectorVisible = !workspace.inspectorVisible;
                            } else {
                                workspace.inspectorVisible = true;
                                workspace.inspectorSpaceRequested();
                            }
                        }
                    }
                }

                EchoMenu {
                    id: sourceActions
                    minimumWidth: 210

                    Instantiator {
                        model: {
                            const entries = [];
                            if (!sourceRail.visible) {
                                entries.push({text: qsTr("Generate a sound"), icon: "sparkles", enabled: true,
                                    run: () => generationMenu.popup(sourceActionsButton, 0, sourceActionsButton.height)});
                            }
                            if (!workspace.editingProjectClip) {
                                const canUseRecipe = workspace.hasAsset && !workspace.dirty;
                                entries.push(
                                    {text: qsTr("Save as recipe"), icon: "recipe-save",
                                        enabled: canUseRecipe && Number(workspace.asset.adjustmentRevision || 0) > 0,
                                        run: () => workspace.presentSaveProcessingRecipe()},
                                    {text: qsTr("Apply recipe"), icon: "recipe-apply", enabled: canUseRecipe,
                                        run: () => workspace.presentApplyProcessingRecipe()},
                                    {text: qsTr("Manage processing recipes"), icon: "tune",
                                        enabled: workspace.processingRecipes.length > 0,
                                        run: () => workspace.presentProcessingRecipeManager()},
                                    {text: qsTr("Processing history"), icon: "history", enabled: true,
                                        run: () => workspace.presentProcessingHistory()},
                                    {text: renderExporter.running ? qsTr("Export progress") : qsTr("Export"), icon: "export",
                                        enabled: workspace.hasAsset && workspace.asset.pathStatus !== "missing",
                                        run: () => workspace.openExport()}
                                );
                            }
                            return entries;
                        }
                        onObjectAdded: (index, item) => sourceActions.insertItem(index, item)
                        onObjectRemoved: (_, item) => sourceActions.removeItem(item)

                        delegate: EchoMenuItem {
                            required property var modelData
                            text: modelData.text
                            enabled: modelData.enabled
                            icon.source: "qrc:/EchoDesktop/icons/" + modelData.icon + ".svg"
                            onTriggered: modelData.run()
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spaceMd
                Layout.rightMargin: Theme.spaceMd
                visible: !!workspace.acceptedNarrationId

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Narration kept as a separate source. Your current edit is unchanged.")
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontMeta
                    wrapMode: Text.WordWrap
                }
                EchoButton {
                    text: qsTr("Show material")
                    ghost: true
                    onClicked: workspace.showMaterialRequested(workspace.acceptedNarrationId)
                }
                EchoButton {
                    text: "×"
                    Accessible.name: qsTr("Dismiss")
                    ghost: true
                    implicitWidth: 28
                    onClicked: workspace.acceptedNarrationId = ""
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: Theme.canvasSurround

                Rectangle {
                    anchors.fill: parent
                    color: workspace.hasSecondaryTool ? Theme.panelRaised : Theme.transparent
                    clip: true
                    SplitView {
                        id: waveformSplit

                        readonly property int defaultWaveformHeight: 310
                        readonly property int standaloneGripHeight: 12
                        readonly property real expandedHeight: height - standaloneGripHeight - Theme.transportHeight
                        readonly property bool waveformExpanded: editorTimeline.height >= expandedHeight - 1
                        property real waveformHeight: defaultWaveformHeight
                        property real waveformHeightWithTool: 210

                        anchors.fill: parent
                        orientation: Qt.Vertical

                        function toggleWaveformHeight(): void {
                            waveformHeight = waveformExpanded ? defaultWaveformHeight : expandedHeight;
                            editorTimeline.SplitView.preferredHeight = waveformHeight;
                        }

                        // Keep the standalone height separate from the shared space in analysis modes.
                        Connections {
                            target: workspace
                            function onHasSecondaryToolChanged(): void {
                                editorTimeline.SplitView.preferredHeight = workspace.hasSecondaryTool
                                    ? waveformSplit.waveformHeightWithTool : waveformSplit.waveformHeight;
                            }
                        }
                        onResizingChanged: {
                            if (resizing)
                                return;
                            if (workspace.hasSecondaryTool)
                                waveformHeightWithTool = editorTimeline.SplitView.preferredHeight;
                            else
                                waveformHeight = editorTimeline.SplitView.preferredHeight;
                        }

                        handle: Rectangle {
                            id: grip
                            objectName: "waveformHeightGrip"
                            implicitHeight: workspace.hasSecondaryTool ? 7 : waveformSplit.standaloneGripHeight
                            color: SplitHandle.pressed ? Theme.surfaceSelected : SplitHandle.hovered ? Theme.surfaceSubtle : Theme.panelRaised
                            ToolTip.visible: !workspace.hasSecondaryTool && SplitHandle.hovered && !SplitHandle.pressed
                            ToolTip.delay: 700
                            ToolTip.text: qsTr("Drag to resize the waveform vertically")

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width
                                height: 1
                                color: Theme.border
                            }

                            Rectangle {
                                anchors.centerIn: parent
                                width: grip.SplitHandle.hovered || grip.SplitHandle.pressed ? 52 : 32
                                height: 2
                                radius: 1
                                color: grip.SplitHandle.pressed ? Theme.accent : Theme.textDisabled

                                Behavior on width {
                                    NumberAnimation {
                                        duration: 90
                                    }
                                }
                            }

                            HoverHandler {
                                cursorShape: Qt.SplitVCursor
                            }
                        }

                        SoundEditorTimeline {
                            id: editorTimeline
                            objectName: "sourceEditorTimeline"

                            SplitView.fillWidth: true
                            SplitView.preferredHeight: waveformSplit.defaultWaveformHeight
                            SplitView.minimumHeight: workspace.hasSecondaryTool ? 148 : 172
                            SplitView.maximumHeight: workspace.hasSecondaryTool ? 420 : Infinity
                            toolsHost: timelineToolsHost
                            alignedTimeAxisLeftInset: workspace.spectralFocus ? spectralView.timeAxisLeftInset : -1
                            alignedTimeAxisRightInset: workspace.spectralFocus ? spectralView.timeAxisRightInset : -1
                            waveformData: workspace.waveformData
                            waveformPreparing: workspace.waveformPreparing
                            sourceDurationMillis: adjustmentDraft.sourceDurationMillis
                            trimStartMillis: adjustmentDraft.trimStartMillis
                            trimEndMillis: adjustmentDraft.trimEndMillis
                            fadeInMillis: adjustmentDraft.fadeInMillis
                            fadeOutMillis: adjustmentDraft.fadeOutMillis
                            fadeInCurve: adjustmentDraft.fadeInCurve
                            fadeOutCurve: adjustmentDraft.fadeOutCurve
                            gainCentibels: adjustmentDraft.gainCentibels
                            playbackPositionMillis: workspace.hasAsset && workspace.ownsActivePlayback() ? player.position : adjustmentDraft.trimStartMillis
                            isPlaying: workspace.ownsActivePlayback() && player.playing
                            draft: adjustmentDraft
                            enabled: workspace.hasAsset && workspace.asset.pathStatus !== "missing"

                            onTrimRequested: function (startMillis, endMillis) {
                                adjustmentDraft.setTrimRange(startMillis, endMillis);
                            }
                            onFadeRequested: function (fadeIn, fadeOut) {
                                adjustmentDraft.setFades(fadeIn, fadeOut);
                            }
                            onGainRequested: gain => adjustmentDraft.setGain(gain)
                            onSeekRequested: millis => workspace.seekOrLoad(millis)
                            onPlayPauseRequested: workspace.togglePlayback()
                            onEditGestureStarted: adjustmentDraft.beginGesture()
                            onEditGestureFinished: adjustmentDraft.endGesture()
                            onUndoRequested: adjustmentDraft.undo()
                            onRedoRequested: adjustmentDraft.redo()
                        }

                        SpectrogramView {
                            id: spectralView
                            objectName: "sourceSpectrogram"
                            visible: workspace.spectralFocus
                            SplitView.fillWidth: true
                            SplitView.fillHeight: true
                            SplitView.minimumHeight: 360
                            scaleImageUrl: spectrogramPreview.scaleImageUrl
                            imageUrl: spectrogramPreview.imageUrl
                            loading: spectrogramPreview.running
                            sourceDurationMillis: adjustmentDraft.sourceDurationMillis
                            viewStartRatio: editorTimeline.viewStartRatio
                            viewEndRatio: editorTimeline.viewEndRatio
                            progress: adjustmentDraft.sourceDurationMillis > 0
                                ? (workspace.hasAsset && workspace.ownsActivePlayback() ? player.position : adjustmentDraft.trimStartMillis) / adjustmentDraft.sourceDurationMillis
                                : 0
                            hasTimeSelection: editorTimeline.hasTimeSelection
                            selectionStartRatio: adjustmentDraft.sourceDurationMillis > 0 ? editorTimeline.selectionStartMillis / adjustmentDraft.sourceDurationMillis : 0
                            selectionEndRatio: adjustmentDraft.sourceDurationMillis > 0 ? editorTimeline.selectionEndMillis / adjustmentDraft.sourceDurationMillis : 0
                            layerEnabled: adjustmentDraft.spectralRepair.enabled
                            regions: adjustmentDraft.spectralRepair.regions
                            canCreateRenderedWorkingCopy: !workspace.editingProjectClip && workspace.hasAsset && workspace.asset.pathStatus !== "missing" && !workspace.dirty
                            hasRenderedWorkingCopy: workspace.renderedSpectralWorkingCopies.length > 0
                            renderedWorkingCopyRunning: renderedSpectralWorkingCopy.running
                            renderedWorkingCopyReady: workspace.renderedSpectralWorkingCopies.some(function(copy) {
                                return copy.enabled && copy.upstreamCurrent && copy.cachePath.length > 0;
                            })
                            renderedWorkingCopyError: renderedSpectralWorkingCopy.errorText
                            renderedEraseMode: workspace.renderedSpectralEraseMode
                            renderedWorkingCopyOperationCount: {
                                const copy = workspace.activeRenderedSpectralWorkingCopy();
                                return copy ? Number(copy.operationCount) : 0;
                            }
                            onLayerEnabledRequested: enabled => adjustmentDraft.setSpectralRepairEnabled(enabled)
                            noiseSettings: adjustmentDraft.spectralRepair.noiseProfile || null
                            noiseLearning: noiseProfile.running
                            noiseLearningError: workspace.noiseCaptureObsolete ? 3 : noiseProfile.error
                            noiseAvailable: workspace.hasAsset && workspace.asset.pathStatus!=="missing"
                            onNoiseCaptureRequested: (start,end) => workspace.captureNoise(start,end)
                            onNoiseCancelRequested: { noiseProfile.cancel(); workspace.noiseCaptureIdentity=""; }
                            onNoiseEdited: (key,value) => adjustmentDraft.editNoiseProfile(key,value)
                            onNoiseClearRequested: { noiseProfile.cancel(); workspace.noiseCaptureIdentity=""; adjustmentDraft.setNoiseProfile(null); }
                            onNoiseAuditionRequested: residue => workspace.auditionNoise(residue)
                            onViewportChanged: workspace.refreshSpectrogramPreview()
                            onRegionUpdated: (index,value) => adjustmentDraft.updateSpectralRepairRegion(index,value)
                            onRegionsAppended: values => adjustmentDraft.appendSpectralRepairRegions(values)
                            onRegionRemoved: index => adjustmentDraft.removeSpectralRepairRegion(index)
                            onGestureStarted: adjustmentDraft.beginGesture()
                            onGestureFinished: adjustmentDraft.endGesture()
                            onAuditionRequested: (selection,bandOnly) => workspace.auditionSpectralSelection(selection,bandOnly)
                            onClearRequested: adjustmentDraft.clearSpectralRepairRegions()
                            onRenderedWorkingCopyRequested: { if (!workspace.editingProjectClip) renderedSpectralWorkingCopy.createFromSavedAsset(workspace.asset); }
                            onRenderedEraseModeRequested: function(enabled) {
                                workspace.renderedSpectralEraseMode = enabled;
                                workspace.refreshSpectrogramPreview();
                            }
                            onRenderedEraseRequested: function(startMillis, endMillis, lowHertz, highHertz) {
                                const copy = workspace.activeRenderedSpectralWorkingCopy();
                                if (!copy || !workspace.hasAsset)
                                    return;
                                renderedSpectralWorkingCopy.eraseRegion(
                                    workspace.asset.id,
                                    Number(copy.id),
                                    copy.cachePath,
                                    startMillis,
                                    endMillis,
                                    lowHertz,
                                    highHertz
                                );
                            }
                            onRenderedWorkingCopyAuditionRequested: {
                                const copy = workspace.activeRenderedSpectralWorkingCopy();
                                if (copy)
                                    player.play(copy.cachePath);
                            }
                        }

                        SoundTranscriptPanel {
                            id: transcriptPanel
                            visible: workspace.transcriptFocus
                            SplitView.fillWidth: true; SplitView.fillHeight: true; SplitView.minimumHeight: 330
                            asset: workspace.asset
                            revisionKey: JSON.stringify(adjustmentDraft.snapshot())
                            rangeStart: editorTimeline.hasTimeSelection ? editorTimeline.selectionStartMillis : adjustmentDraft.trimStartMillis
                            rangeEnd: editorTimeline.hasTimeSelection ? editorTimeline.selectionEndMillis : adjustmentDraft.trimEndMillis
                            trimStart: adjustmentDraft.trimStartMillis; trimEnd: adjustmentDraft.trimEndMillis
                            onRangeRequested: (start,end,play) => {
                                editorTimeline.selectionStartMillis=start; editorTimeline.selectionEndMillis=end; editorTimeline.hasTimeSelection=true;
                                editorTimeline.fitSelection();
                                if (play) { workspace.auditionOriginal=true; editorTimeline.loopSelection=true; workspace.playFrom(start); }
                            }
                            onEditsRequested: (kind,ranges) => {
                                const result = adjustmentDraft.editSourceRanges(ranges,kind);
                                if (result.ok && result.changed) player.stop();
                                transcriptPanel.finishEdit(result);
                            }
                        }
                        SoundClickRepairPanel {
                            id: clickRepairPanel
                            visible: workspace.clickRepairFocus
                            SplitView.fillWidth: true; SplitView.fillHeight: true; SplitView.minimumHeight: 330
                            asset: workspace.asset; draft: adjustmentDraft; controller: clickAnalysis
                            rangeStart: editorTimeline.hasTimeSelection ? editorTimeline.selectionStartMillis : adjustmentDraft.trimStartMillis
                            rangeEnd: editorTimeline.hasTimeSelection ? editorTimeline.selectionEndMillis : adjustmentDraft.trimEndMillis
                            onRangeRequested: (start,end,play,original) => {
                                editorTimeline.selectionStartMillis=start; editorTimeline.selectionEndMillis=end; editorTimeline.hasTimeSelection=true;
                                editorTimeline.fitSelection();
                                if (play) { workspace.auditionOriginal=original; editorTimeline.loopSelection=true; workspace.playFrom(start); }
                            }
                            onRepairRequested: candidates => {
                                const result = adjustmentDraft.applyClickRepairs(candidates);
                                if (result.ok && result.changed) player.stop();
                                clickRepairPanel.finishEdit(result);
                            }
                        }

                        Item {
                            id: waveformTransportHost
                            visible: !workspace.hasSecondaryTool
                            SplitView.fillWidth: true
                            SplitView.fillHeight: true
                            SplitView.minimumHeight: Theme.transportHeight
                        }
                    }
                }
            }

            Item {
                id: analysisTransportHost
                visible: workspace.hasSecondaryTool
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.transportHeight
            }

            Rectangle {
                parent: workspace.hasSecondaryTool ? analysisTransportHost : waveformTransportHost
                width: parent.width
                height: Theme.transportHeight
                color: Theme.chrome

                Rectangle {
                    width: parent.width
                    height: 1
                    color: Theme.border
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spaceSm
                    anchors.rightMargin: Theme.spaceSm
                    spacing: 4

                    EchoIconButton {
                        source: workspace.ownsActivePlayback() && player.playing ? "qrc:/EchoDesktop/icons/pause.svg" : "qrc:/EchoDesktop/icons/play.svg"
                        toolTipText: workspace.ownsActivePlayback() && player.playing ? qsTr("Pause") : qsTr("Play")
                        enabled: workspace.hasAsset && workspace.asset.pathStatus !== "missing"
                        buttonSize: Theme.transportPlaySize
                        iconSize: 18
                        primary: true
                        onClicked: workspace.togglePlayback()
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/stop.svg"
                        toolTipText: qsTr("Stop")
                        enabled: workspace.ownsActivePlayback()
                        onClicked: player.stop()
                    }
                    Text {
                        text: workspace.formatDuration(editorTimeline.playbackPositionMillis) + " / " + workspace.formatDuration(adjustmentDraft.sourceDurationMillis)
                        color: Theme.textPrimary
                        font.family: "Menlo"
                        font.pixelSize: Theme.fontSection
                        font.weight: Font.Medium
                    }

                    RowLayout {
                        id: timelineToolsHost
                        Layout.fillWidth: true
                    }
                    Rectangle {
                        Layout.preferredWidth: 1
                        Layout.preferredHeight: 14
                        color: Theme.border
                    }
                    EchoSegmentedControl {
                        Layout.preferredWidth: 118
                        Accessible.name: qsTr("Audition")
                        model: [qsTr("Adjusted"), qsTr("Original")]
                        currentIndex: workspace.auditionOriginal ? 1 : 0
                        onActivated: index => workspace.setOriginalAudition(index === 1)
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
            readonly property bool showInspector: workspace.inspectorVisible
                && workspace.inspectorSpaceAvailable && !workspace.hasSecondaryTool
            visible: showInspector || workspace.videoReferenceHeight > 0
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
            SoundAdjustmentEditor {
                id: adjustmentEditor
                visible: inspectorColumn.showInspector
                Layout.fillWidth: true
                Layout.fillHeight: true
                draft: adjustmentDraft
                meterSource: player
                analyzer: loudnessAnalyzer
                sourcePath: workspace.hasAsset ? workspace.asset.path : ""
                analysisKey: workspace.adjustmentKey()
                editingClip: workspace.editingProjectClip
                hasTimeSelection: editorTimeline.hasTimeSelection
                selectionStartMillis: editorTimeline.selectionStartMillis
                selectionEndMillis: editorTimeline.selectionEndMillis
            }
            Rectangle {
                visible: !inspectorColumn.showInspector
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: Theme.panelRaised
            }
        }
    }

    ProcessingRecipeSaveDialog {
        id: processingRecipeSaveDialog

        onSaveRequested: function (name, componentIds) {
            const recipeId = backend.createProcessingRecipe(name, workspace.asset.id, componentIds);
            if (recipeId.length > 0) {
                workspace.refreshProcessingRecipes();
                workspace.showProcessingRecipeNotice(qsTr("Processing recipe saved."));
            } else {
                workspace.showProcessingRecipeNotice(qsTr("The processing recipe could not be saved."));
            }
        }
    }

    ProcessingRecipeApplyDialog {
        id: processingRecipeApplyDialog

        onRecipeSelected: recipeId => selectedRecipeId = recipeId
        onMergeModeSelected: mode => mergeMode = mode
        onApplyRequested: function (recipeId, mergeMode, targetIds) {
            const receipt = backend.applyProcessingRecipe(recipeId, targetIds, mergeMode);
            if (receipt && receipt.batchId) {
                workspace.lastProcessingRecipeBatchId = receipt.batchId;
                workspace.refreshProcessingHistory();
                workspace.showProcessingRecipeNotice(qsTr("Processing recipe applied."));
            } else {
                workspace.lastProcessingRecipeBatchId = "";
                workspace.showProcessingRecipeNotice(qsTr("The processing recipe could not be applied."));
            }
        }
    }

    ProcessingRecipeManagerDialog {
        id: processingRecipeManagerDialog

        onRecipeSelected: recipeId => selectedRecipeId = recipeId
        onRenameRequested: function (recipeId, name) {
            if (backend.renameProcessingRecipe(recipeId, name)) {
                workspace.refreshProcessingRecipeManager(recipeId);
                workspace.showProcessingRecipeNotice(qsTr("Processing recipe renamed."));
            } else {
                workspace.showProcessingRecipeNotice(qsTr("The processing recipe could not be renamed."));
            }
        }
        onUpdateRequested: function (recipeId, componentIds) {
            const revision = backend.updateProcessingRecipe(recipeId, sourceAssetId, componentIds);
            if (revision > 0) {
                workspace.refreshProcessingRecipeManager(recipeId);
                workspace.showProcessingRecipeNotice(qsTr("Processing recipe version %1 added.").arg(revision));
            } else {
                workspace.showProcessingRecipeNotice(qsTr("The processing recipe could not be updated."));
            }
        }
        onArchiveRequested: function (recipeId) {
            if (backend.archiveProcessingRecipe(recipeId)) {
                workspace.refreshProcessingRecipeManager("");
                workspace.showProcessingRecipeNotice(qsTr("Processing recipe archived."));
            } else {
                workspace.showProcessingRecipeNotice(qsTr("The processing recipe could not be archived."));
            }
        }
    }

    ProcessingHistoryDialog {
        id: processingHistoryDialog

        historyModel: workspace.processingHistory
        modelRevision: workspace.processingHistoryModelRevision
        onRevertRequested: batchId => workspace.revertProcessingRecipeBatch(batchId)
    }

    Dialog {
        id: projectReloadConfirmation
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(480, parent.width - 32)
        modal: true
        title: workspace.editingProjectClip ? qsTr("Reload the latest project version?") : qsTr("Reload the latest saved sound?")
        standardButtons: Dialog.Cancel
        contentItem: ColumnLayout {
            Text {
                Layout.fillWidth: true
                text: workspace.editingProjectClip
                    ? qsTr("Reloading discards this clip's unsaved edits and opens the latest project version. Cancel keeps your edits here.")
                    : qsTr("Reloading discards this sound's unsaved edits and undo history. Cancel keeps your edits here.")
                color: Theme.textPrimary
                font.pixelSize: Theme.fontBody
                wrapMode: Text.WordWrap
            }
            EchoButton {
                text: workspace.editingProjectClip ? qsTr("Discard clip edits and reload") : qsTr("Discard sound edits and reload")
                onClicked: projectReloadConfirmation.accept()
            }
        }
        onAccepted: {
            if (!workspace.editingProjectClip) {
                workspace.reloadSavedSource();
                return;
            }
            const latest = backend.soundAssembly(workspace.projectDocument.id);
            if (!latest || latest.error) {
                workspace.showProcessingRecipeNotice(latest && latest.error ? latest.error : qsTr("The project could not be reloaded. Your edits are still here."));
                return;
            }
            player.stop();
            adjustmentDraft.resetFromAsset();
            workspace.projectRevisionConflict = false;
            processingRecipeNoticePopup.close();
            workspace.projectRevisionReloaded(latest);
        }
    }

    Popup {
        id: processingRecipeNoticePopup

        parent: Overlay.overlay
        x: Math.round((parent.width - width) / 2)
        y: 18
        implicitWidth: Math.min(700, parent.width - 32)
        implicitHeight: processingRecipeNoticeRow.implicitHeight + 20
        padding: 0
        closePolicy: Popup.NoAutoClose

        background: Rectangle {
            radius: Theme.controlRadius
            color: Theme.panelRaised
            border.width: 1
            border.color: Theme.borderStrong
        }

        contentItem: RowLayout {
            id: processingRecipeNoticeRow

            spacing: 10

            Text {
                Layout.fillWidth: true
                text: workspace.processingRecipeNotice
                wrapMode: Text.WordWrap
                color: Theme.textPrimary
                font.pixelSize: Theme.fontBody
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }

            EchoButton {
                visible: workspace.projectRevisionConflict || workspace.sourceRevisionConflict
                text: workspace.editingProjectClip ? qsTr("Reload project…") : qsTr("Reload saved sound…")
                onClicked: projectReloadConfirmation.open()
            }
            EchoButton {
                visible: workspace.lastProcessingRecipeBatchId.length > 0
                text: qsTr("Undo batch")
                ghost: true
                onClicked: workspace.revertLastProcessingRecipeApplication()
            }
        }
    }

    Timer {
        id: processingRecipeNoticeTimer
        interval: workspace.lastProcessingRecipeBatchId.length > 0 ? 6000 : 2600
        onTriggered: if (!workspace.projectRevisionConflict && !workspace.sourceRevisionConflict) processingRecipeNoticePopup.close()
    }
    GeneratedMaterialMenu {
        id: generationMenu
        assemblyId: workspace.editingProjectClip ? workspace.projectDocument.id || "" : ""
        onMaterialAccepted: assetId => workspace.acceptedNarrationId=assetId
    }

}
