.pragma library
.import "SoundAssemblyEditing.js" as Editing

// Transcripts are timed on the immutable asset. A clip refers to its saved
// revision's rendered time, including any cuts, silence and source offsets.
function passages(document, assets, readRecords, filter) {
    const records = new Map();
    const result = [];
    for (const track of document.tracks) {
        if (track.muted || (filter && !filter.tracks.includes(track.id))) continue;
        for (const clip of track.clips) {
            if (clip.muted || (filter && filter.clips.length && !filter.clips.includes(clip.id))) continue;
            const asset = assets.find(item => item.id === clip.assetId);
            if (!asset) continue;
            if (!records.has(asset.id)) records.set(asset.id, readRecords(asset.id));
            const pinned = Editing.pinnedSource(clip, document.clipSources || [], assets);
            if (!pinned) continue;
            const spans = Editing.visibleSpans(Editing.sourceSpans(pinned, Number(asset.durationMillis)), clip);
            for (const span of spans) {
                if (span.silent) continue;
                const offset = clip.timelineStartMillis + span.offset - span.sourceStart;
                for (const segment of records.get(asset.id)) {
                    const sourceStart = Math.round(Number(segment.start) * 1000);
                    const sourceEnd = Math.round(Number(segment.end) * 1000);
                    const startMs = Math.max(sourceStart, span.sourceStart) + offset;
                    const endMs = Math.min(sourceEnd, span.sourceEnd) + offset;
                    const text = String(segment.text || "").trim().slice(0, 300);
                    if (!text || !Number.isFinite(startMs) || !Number.isFinite(endMs) || endMs <= startMs) continue;
                    if (filter && filter.range && (endMs <= filter.range.start || startMs >= filter.range.end)) continue;
                    const entry = {trackId: track.id, clipId: clip.id, speaker: String(track.name).slice(0, 100),
                        startMs: startMs, endMs: endMs, text: text};
                    if (sourceStart < span.sourceStart || sourceEnd > span.sourceEnd) entry.partial = true;
                    result.push(entry);
                }
            }
        }
    }
    result.sort((a, b) => a.startMs - b.startMs || a.endMs - b.endMs || a.trackId.localeCompare(b.trackId));
    return {total: result.length, passages: result.slice(0, 512).map((row, index) =>
        Object.assign(row, {id: "speech-" + (index + 1)}))};
}

function sourceSegments(scoped, full) {
    const accepted = [];
    const covered = [];
    for (const record of scoped) {
        const range = {start: Number(record.start_millis) / 1000, end: Number(record.end_millis) / 1000};
        let segments = record.transcript ? record.transcript.segments || [] : [];
        if (!segments.length) continue;
        const words = record.alignment ? record.alignment.items || [] : [];
        if (segments.length === 1 && words.length) {
            const line = segments[0];
            const start = Math.max(line.start, words[0].start);
            const end = Math.min(line.end, words.reduce((last, word) => Math.max(last, word.end), start));
            if (end > start) segments = [Object.assign({}, line, {start: start, end: end})];
        }
        for (const segment of segments) {
            if (!covered.some(existing => segment.start < existing.end && segment.end > existing.start))
                accepted.push(segment);
        }
        covered.push(range);
    }
    for (const segment of full.length ? full[0].segments || [] : []) {
        if (!covered.some(existing => segment.start < existing.end && segment.end > existing.start))
            accepted.push(segment);
    }
    return accepted;
}

function sections(markers, duration) {
    return (markers || []).filter(marker => marker.endMillis > marker.startMillis && marker.endMillis <= duration)
        .slice().sort((a, b) => a.startMillis - b.startMillis || a.id.localeCompare(b.id))
        .map((marker, index) => ({id: "section-" + (index + 1), label: String(marker.name).slice(0, 120),
            startMs: marker.startMillis, endMs: marker.endMillis}));
}

function musicJoins(cuts) {
    let removed = 0;
    return cuts.map(cut => {
        const join = cut.start_ms - removed;
        removed += cut.end_ms - cut.start_ms;
        return join;
    });
}

function smoothMusicJoins(tracks, cuts) {
    const joins = musicJoins(cuts);
    const result = [];
    for (const track of tracks) {
        const clips = track.clips.map(clip => Object.assign({}, clip));
        for (const join of joins) {
            if (!clips.length) continue;
            const right = clips.find(clip => clip.timelineStartMillis === join);
            if (!right) return null;
            if (join === 0) {
                // A ripple trim can open on a sustained signal. De-click the
                // new start without moving the first downbeat or using pre-roll.
                right.fadeInMillis = Math.min(3, right.sourceEndMillis - right.sourceStartMillis);
                right.fadeInCurve = "linear";
                continue;
            }
            const left = clips.find(clip => Editing.end(clip) === join);
            if (!left || left.assetId !== right.assetId) return null;
            const fade = Math.min(8, right.sourceStartMillis,
                left.sourceEndMillis - left.sourceStartMillis - left.fadeInMillis);
            if (fade <= 0) continue;
            // Use a pre-roll handle from the next clip. Its downbeat stays
            // at the splice, after the crossfade has reached full gain.
            left.fadeOutMillis = fade;
            left.fadeOutCurve = "linear";
            right.sourceStartMillis -= fade;
            right.timelineStartMillis -= fade;
            right.fadeInMillis = fade;
            right.fadeInCurve = "linear";
        }
        result.push(Object.assign({}, track, {clips}));
    }
    return result;
}
