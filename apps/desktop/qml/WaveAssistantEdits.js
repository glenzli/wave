.pragma library
.import "SoundAutomation.js" as Automation
.import "SoundAssemblyEditing.js" as Editing
.import "WaveRoughCut.js" as RoughCut

// Projected context uses source-time evidence and native parameters. Paths,
// media bytes, source metadata and runtime credentials stay in the editor.
function sourceEnvelope(levels, duration, selection) {
    if (!levels.length || !(duration > 0)) return null;
    const ratio=(selection ? selection.endMs-selection.startMs : duration)/duration;
    let level=levels[0];
    for(const candidate of levels)
        if(candidate.mins.length*ratio>=160) level=candidate;
    const count = Math.min(level.mins.length, level.maxs.length);
    if (!count) return null;
    // The engine's immutable mono-folded waveform is canonical 48 kHz.
    const bucketMs = Number(level.samplesPerBucket) * 1000 / 48000;
    if (!(bucketMs > 0)) return null;
    const start = Math.max(0, selection ? selection.startMs : 0);
    const end = Math.min(duration, selection ? selection.endMs : duration);
    const first = Math.min(count, Math.floor(start / bucketMs));
    const last = Math.min(count, Math.ceil(end / bucketMs));
    const stride = Math.max(1, Math.ceil((last - first) / 160));
    const peaks = [];
    let maximum = 0;
    for (let index = first; index < last; index += stride) {
        const next = Math.min(last, index + stride);
        let peak = 0;
        for (let bucket = index; bucket < next; ++bucket)
            peak = Math.max(peak, Math.abs(level.mins[bucket]), Math.abs(level.maxs[bucket]));
        maximum = Math.max(maximum, peak);
        // Approximate dBFS on the folded source, bounded to avoid huge contexts.
        peaks.push({startMs: Math.max(start, Math.round(index * bucketMs)), endMs: Math.min(end, Math.round(next * bucketMs)),
            peakDbfs: Math.round(20 * Math.log10(Math.max(0.000001, peak)) * 10) / 10});
    }
    return {kind:"original_mono_peak_envelope", samplePeakDbfs:Math.round(20*Math.log10(Math.max(0.000001,maximum))*10)/10, windows:peaks};
}

function assemblyBase(assembly, document, scope, selectedTracks, fingerprint, expectedBase) {
    const project = ["multitrack", document.id, document.revisionId, assembly.authoredJson(document), scope];
    const targets = [assembly.timelineEditSelection, selectedTracks, assembly.selectedClipIds];
    const base = fingerprint(JSON.stringify([...project, assembly.editingRange, ...targets]));
    // Earlier projects keyed proposals to the transport.
    if (expectedBase && expectedBase !== base && !assembly.timeSelection) {
        const legacy = fingerprint(JSON.stringify(
            [...project, assembly.selectionBounds, ...targets, Math.round(assembly.playheadMillis)]));
        if (expectedBase === legacy)
            return legacy;
    }
    return base;
}

function dialogueReviewInputs(document, edits) {
    const targetIds = new Set(edits.map(edit => edit.clip_id));
    const tracks = [];
    for (const track of document.tracks) {
        const clips = track.clips.filter(clip => targetIds.has(clip.id) || edits.some(edit =>
            clip.timelineStartMillis < edit.plan.end_ms && Editing.end(clip) > edit.plan.start_ms));
        if (clips.length || track.solo) {
            const mix = Object.assign({}, track, {clips});
            delete mix.name;
            tracks.push(mix);
        }
    }
    return JSON.stringify([document.master, document.buses || [], tracks]);
}

function context(shell, editor, assembly, scope, includeTranscript, fingerprint, expectedBase) {
    if (shell.multitrack && assembly.hasDocument) {
        const document = assembly.document;
        if (scope === "music") {
            const grid = shell.rhythmMusicGrid();
            if (!grid) return null;
            const duration = Math.round(assembly.durationMillis);
            return {
                mode:"multitrack", scope:scope, durationMs:duration, selection:null,
                state:{title:document.name, musicCutGrid:grid,
                    tracks:document.tracks.filter(track => track.clips.length).map(track => ({name:track.name})),
                    roughCutSections:RoughCut.sections(document.markers, duration).map(section =>
                        ({label:section.label, startMs:section.startMs, endMs:section.endMs}))},
                base:assemblyBase(assembly, document, scope, [], fingerprint, expectedBase)
            };
        }
        const selectedTracks = assembly.selectedTrackIndex >= 0 && assembly.selectedTrackIndex < document.tracks.length
            ? [document.tracks[assembly.selectedTrackIndex].id] : [];
        for (const track of document.tracks)
            if (track.clips.some(c => assembly.selectedClipIds.includes(c.id)) && !selectedTracks.includes(track.id))
                selectedTracks.push(track.id);
        if (scope === "selection" && !assembly.selectionCount && !selectedTracks.length) return null;
        const tracks = document.tracks.map(track => ({id:track.id, name:track.name, gainCentibels:track.gainCentibels,
            volumeAutomation: volumeContext(track.volumeAutomation),
            panPercent:track.panPercent, muted:track.muted, solo:track.solo,
            outputBusId:track.outputBusId || null, sends:track.sends || [], inserts:track.inserts || [],
            clips:track.clips.map(c => {
                const summary = {id:c.id,assetId:c.assetId,sourceStartMillis:c.sourceStartMillis,
                    sourceEndMillis:c.sourceEndMillis,timelineStartMillis:c.timelineStartMillis,gainCentibels:c.gainCentibels,
                    panPercent:c.panPercent,fadeInMillis:c.fadeInMillis,fadeOutMillis:c.fadeOutMillis,muted:c.muted,
                    sceneEnvelopeAvailable:!c.gainEnvelope?.points?.length};
                if (assembly.selectedClipIds.includes(c.id) && c.gainEnvelope && c.gainEnvelope.enabled)
                    summary.gainEnvelopePoints = c.gainEnvelope.points.slice(0,32);
                return summary;
            })}));
        const buses = (document.buses || []).map(bus => ({id:bus.id, name:bus.name,
            gainCentibels:bus.gainCentibels, panPercent:bus.panPercent, muted:bus.muted, inserts:bus.inserts || [],
            volumeAutomation:volumeContext(bus.volumeAutomation)}));
        const projectMaterials = (shell.assets || [])
            .filter(asset => asset.pathStatus === "present" && Number(asset.durationMillis) > 0)
            .slice(0, 128)
            .map(asset => ({
                id: asset.id,
                name: String(asset.sourceTitle || String(asset.path || "").split("/").pop() || "").slice(0, 120),
                durationMs: Number(asset.durationMillis)
            }));
        const range = assembly.editingRange;
        const timelineSelection = assembly.timelineEditSelection;
        const duration = Math.round(assembly.durationMillis);
        const filter = scope === "selection" ? {tracks: selectedTracks, clips: assembly.selectedClipIds, range: range} : null;
        const evidence = includeTranscript ? RoughCut.passages(document, shell.assets || [],
            assetId => shell.roughCutTranscript(assetId), filter) : {passages: [], total: 0};
        const playhead = Math.round(assembly.playheadMillis);
        return {
            mode:"multitrack", scope:scope, durationMs:duration,
            selection:range ? {startMs:Math.round(range.start),endMs:Math.round(range.end)} : null,
            selectedTracks:selectedTracks, selectedClips:assembly.selectedClipIds.slice(), transcript:evidence.passages,
            state:{tracks:tracks,buses:buses,projectMaterials:projectMaterials,timelineSelection:timelineSelection,timeSelection:assembly.selectedTimeRange,
                roughCutSections:scope === "project" ? RoughCut.sections(document.markers, duration) : [],
                timelineTranscriptTruncated:evidence.total > evidence.passages.length,
                playheadMillis:playhead,master:document.master},
            base:assemblyBase(assembly, document, scope, selectedTracks, fingerprint, expectedBase)
        };
    }
    if (scope === "music") return null;
    if (!editor.hasAsset) {
        if(scope !== "project") return null;
        return {mode:"empty",scope:"project",durationMs:0,selection:null,
            selectedTracks:[],selectedClips:[],transcript:[],state:{},base:fingerprint("empty")};
    }
    const d = editor.adjustment;
    const timeline = editor.timeline;
    const duration = Number(editor.asset.durationMillis);
    const selection = timeline.hasTimeSelection ? {startMs:timeline.selectionStartMillis,endMs:timeline.selectionEndMillis} : null;
    if (scope === "selection" && !selection) return null;
    const record = includeTranscript ? editor.transcriptPanel.record : null;
    const transcript = [];
    if (record) {
        const units = (record.units || []).length ? record.units : (record.segments || []);
        for (const unit of units) {
            const start = Math.round(Number(unit.start) * 1000);
            const end = Math.round(Number(unit.end) * 1000);
            if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) continue;
            if (scope === "selection" && selection && (end <= selection.startMs || start >= selection.endMs)) continue;
            transcript.push({startMs:start,endMs:end,text:String(unit.text || "").slice(0,300)});
            if (transcript.length >= 512) break;
        }
    }
    return {
        mode:"waveform", scope:scope, durationMs:duration, selection:selection,
        selectedTracks:[], selectedClips:[], transcript:transcript,
        base:fingerprint(JSON.stringify(["waveform",editor.asset.id,shell.clipId,d.baseAdjustmentRevision,d.snapshot(),scope,selection])),
        state:{
            editingPinnedClip: !!shell.clipId,
            trimStartMillis:d.trimStartMillis,trimEndMillis:d.trimEndMillis,gainCentibels:d.gainCentibels,
            lowCutHertz:d.lowCutHertz,fadeInMillis:d.fadeInMillis,fadeOutMillis:d.fadeOutMillis,
            sampleRate:editor.asset.sampleRate,channelCount:editor.asset.channelCount,
            sourceEnvelope:sourceEnvelope(editor.waveformLevels,duration,scope === "selection" ? selection : null),
            equalizerEnabled:d.equalizerEnabled,equalizerBands:d.equalizerBands,
            compressorEnabled:d.compressorEnabled,compressorThresholdCentibels:d.compressorThresholdCentibels,
            compressorRatioTenths:d.compressorRatioTenths,compressorAttackMillis:d.compressorAttackMillis,
            compressorReleaseMillis:d.compressorReleaseMillis,compressorMakeupCentibels:d.compressorMakeupCentibels,
            noiseReductionEnabled:d.noiseReductionEnabled,noiseReductionCentibels:d.noiseReductionCentibels,
            deHumEnabled:d.deHumEnabled,deHumFundamentalHertz:d.deHumFundamentalHertz,deClickEnabled:d.deClickEnabled,
            deEsserEnabled:d.deEsserEnabled,limiterEnabled:d.limiterEnabled,limiterCeilingCentibels:d.limiterCeilingCentibels,
            effectChain:d.effectChain,
            editSegments:d.editSegments.map(s=>({startMs:s.sourceStartMillis,endMs:s.sourceEndMillis,state:s.state,gainCentibels:s.gainCentibels,gapAfterMillis:s.gapAfterMillis}))
        }
    };
}

function applySource(editor, edits) {
    const d = editor.adjustment;
    if (d.gestureActive || d.revisionConflict) return false;
    if (!edits.length) return true;
    d.beginGesture();
    try {
        for (const op of edits) {
            switch (op.operation) {
            case "gain":
                d.setGain(op.value);
                if (d.gainCentibels !== op.value) throw new Error("gain");
                break;
            case "low_cut":
                d.setLowCut(op.value);
                if (d.lowCutHertz !== op.value) throw new Error("low cut");
                break;
            case "fades":
                d.setFades(op.fade_in_ms,op.fade_out_ms);
                if (d.fadeInMillis !== op.fade_in_ms || d.fadeOutMillis !== op.fade_out_ms) throw new Error("fades");
                break;
            case "trim":
                d.setTrimRange(op.start_ms,op.end_ms);
                if (d.trimStartMillis !== op.start_ms || d.trimEndMillis !== op.end_ms) throw new Error("trim");
                break;
            case "hide": {
                if (op.start_ms < d.trimStartMillis || op.end_ms > d.trimEndMillis) throw new Error("hide range");
                const result = d.editSourceRanges([{start:op.start_ms,end:op.end_ms}],"hide");
                if (!result.ok) throw new Error("hide");
                break;
            }
            case "mute":
            case "restore": {
                if (op.start_ms < d.trimStartMillis || op.end_ms > d.trimEndMillis) throw new Error("state range");
                const state = op.operation === "mute" ? 1 : 0;
                d.setSelectionState(op.start_ms,op.end_ms,state);
                if (!d.editSegments.filter(s=>s.sourceEndMillis>op.start_ms&&s.sourceStartMillis<op.end_ms).every(s=>s.state===state))
                    throw new Error("state");
                break;
            }
            case "segment_gain": {
                if (op.start_ms < d.trimStartMillis || op.end_ms > d.trimEndMillis) throw new Error("gain range");
                d.splitAt(op.start_ms);
                d.splitAt(op.end_ms);
                for (let index = 0; index < d.editSegments.length; ++index) {
                    const segment = d.editSegments[index];
                    if (segment.sourceStartMillis >= op.start_ms && segment.sourceEndMillis <= op.end_ms)
                        d.setSegmentGain(index,op.value);
                }
                if (!d.editSegments.filter(s=>s.sourceEndMillis>op.start_ms&&s.sourceStartMillis<op.end_ms).every(s=>s.gainCentibels===op.value))
                    throw new Error("segment gain");
                break;
            }
            case "noise_reduction":
                if (!d.containsEffectNode(0)) d.addEffectNode(0);
                d.restorationEnabled = true;
                d.noiseReductionEnabled = op.value > 0;
                d.setRestorationParameter("noiseReduction",op.value);
                if (d.noiseReductionCentibels !== op.value) throw new Error("noise reduction");
                break;
            case "dehum":
                if (!d.containsEffectNode(5)) d.addEffectNode(5);
                d.setDeHumEnabled(true);
                d.setDeHumParameter("fundamental",op.hz);
                if (d.deHumFundamentalHertz !== op.hz) throw new Error("dehum");
                break;
            case "declick":
                if (!d.containsEffectNode(6)) d.addEffectNode(6);
                d.setDeClickEnabled(true);
                d.setDeClickParameter("repair",op.repair_percent);
                break;
            case "deesser":
                if (!d.containsEffectNode(0)) d.addEffectNode(0);
                d.restorationEnabled = true;
                d.deEsserEnabled = true;
                d.setRestorationParameter("deEsserFrequency",op.frequency_hz);
                d.setRestorationParameter("deEsserThreshold",op.threshold);
                d.setRestorationParameter("deEsserReduction",op.value);
                break;
            case "equalizer_band":
                if (!d.containsEffectNode(1)) d.addEffectNode(1);
                d.equalizerEnabled = true;
                d.setEqualizerBand(op.index,op.enabled,op.filter_kind,op.frequency_hz,op.q_hundredths,op.value);
                break;
            case "compressor":
                if (!d.containsEffectNode(2)) d.addEffectNode(2);
                d.setCompressorEnabled(true);
                d.setCompressorParameter("threshold",op.threshold);
                d.setCompressorParameter("ratio",op.ratio_tenths);
                d.setCompressorParameter("attack",op.attack_ms);
                d.setCompressorParameter("release",op.release_ms);
                d.setCompressorParameter("makeup",op.makeup);
                break;
            case "limiter":
                d.setLimiterEnabled(true);
                d.setLimiterParameter("ceiling",op.value);
                if (d.limiterCeilingCentibels !== op.value) throw new Error("limiter");
                break;
            default:
                throw new Error("unsupported operation");
            }
            if (d.editSegments.length > 128) throw new Error("segment limit");
        }
        if (!d.editSegments.some(s=>s.state!==2 || s.gapAfterMillis>0)) throw new Error("empty output");
        d.endGesture();
        return true;
    } catch (error) {
        d.cancelGesture();
        return false;
    }
}

function volumeContext(lane) {
    if (!lane) return null;
    return {enabled: lane.enabled, pointCount: lane.points.length, points: lane.points.slice(0, 40)};
}

function batchClipGains(proposal) {
    if (!proposal || proposal.mode !== "multitrack" || proposal.action || proposal.timeline_plan)
        return [];
    const gains = new Map();
    for (const edit of proposal.edits || []) {
        if (edit.operation !== "clip_gain" || !edit.clip_id)
            return [];
        gains.set(edit.clip_id, edit);
    }
    return gains.size > 1 ? Array.from(gains.values()) : [];
}

function projectAssembly(assembly, edits) {
    if (!assembly.hasDocument || assembly.revisionConflict) return null;
    const next = assembly.copyAssembly(assembly.document);
    for (const op of edits) {
        if (op.track_id) {
            const track = next.tracks.find(t=>t.id===op.track_id);
            if (!track) return null;
            if (op.operation === "track_gain") track.gainCentibels=op.value;
            else if (op.operation === "track_pan") track.panPercent=op.value;
            else if (op.operation === "track_mute") track.muted=op.enabled;
            else if (op.operation === "track_volume_point") {
                if (!Number.isInteger(op.start_ms) || !Number.isInteger(op.value)
                    || op.start_ms < 0 || op.start_ms > assembly.durationMillis
                    || op.value < -9600 || op.value > 1200) return null;
                const current = track.volumeAutomation ? track.volumeAutomation.points : [];
                const points = Automation.setVolumePoint(current, op.start_ms, op.value, assembly.volumeAutomationPointLimit);
                if (!points) return null;
                track.volumeAutomation = {enabled: true, points: points};
            } else return null;
        } else if (op.clip_id) {
            let clip = null;
            for (const track of next.tracks) {
                clip=track.clips.find(c=>c.id===op.clip_id);
                if (clip) break;
            }
            if (!clip) return null;
            if (op.operation === "clip_gain") clip.gainCentibels=op.value;
            else if (op.operation === "clip_pan") clip.panPercent=op.value;
            else if (op.operation === "clip_mute") clip.muted=op.enabled;
            else if (op.operation === "clip_fades") {
                if (op.fade_in_ms + op.fade_out_ms > clip.sourceEndMillis - clip.sourceStartMillis) return null;
                clip.fadeInMillis=op.fade_in_ms;
                clip.fadeOutMillis=op.fade_out_ms;
            } else if (op.operation === "move_clip") {
                if (op.start_ms < 0 || op.start_ms + clip.sourceEndMillis - clip.sourceStartMillis > 14400000) return null;
                clip.timelineStartMillis=op.start_ms;
            } else return null;
        } else return null;
    }
    return next;
}

function applyAssembly(assembly, edits, candidate) {
    if (!edits.length) return true;
    const next = candidate || projectAssembly(assembly, edits);
    if (!next || next.id !== assembly.document.id || next.revisionId !== assembly.document.revisionId) return false;
    // All approved operations publish as one native undo entry.
    assembly.mutate(value => {
        value.tracks = next.tracks;
        if (candidate)
            value.clipSources = candidate.clipSources;
    });
    return true;
}
