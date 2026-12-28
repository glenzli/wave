.pragma library
.import "SoundAssemblyEditing.js" as Editing
.import "SoundAutomation.js" as Automation

// Batch arrangement transforms. Selection is transient; every result preserves
// pinned source revisions and is published by the workspace as one undo step.
function clips(tracks, ids) {
    const selected = new Set(ids);
    const result = [];
    for (const track of tracks)
        for (const clip of track.clips)
            if (selected.has(clip.id))
                result.push(clip);
    return result;
}
function bounds(tracks, ids) {
    const selected = clips(tracks, ids);
    return selected.length ? {start: Math.min(...selected.map(c => c.timelineStartMillis)),
        end: Math.max(...selected.map(Editing.end))} : null;
}
function moveLimits(tracks, ids) {
    const range = bounds(tracks, ids);
    return range ? {minimum: -range.start, maximum: 14400000 - range.end} : {minimum: 0, maximum: 0};
}
function move(tracks, ids, delta) {
    const limit = moveLimits(tracks, ids);
    const offset = Math.round(Editing.clamp(delta, limit.minimum, limit.maximum));
    const selected = new Set(ids);
    return tracks.map(track => Object.assign({}, track, {clips: track.clips.map(clip => selected.has(clip.id)
        ? Object.assign({}, clip, {timelineStartMillis: clip.timelineStartMillis + offset}) : clip)}));
}
function duplicate(tracks, ids, newId, clipLimit) {
    const range = bounds(tracks, ids), selected = clips(tracks, ids);
    if (!range) return {error: "selection"};
    if (tracks.reduce((sum, track) => sum + track.clips.length, 0) + selected.length > clipLimit) return {error: "capacity"};
    const offset = range.end - range.start;
    if (range.end + offset > 14400000) return {error: "duration"};
    const copies = selected.map(clip => Object.assign({}, clip, {id: newId(), timelineStartMillis: clip.timelineStartMillis + offset}));
    return {tracks: tracks.map(track => Object.assign({}, track, {clips: track.clips.concat(copies.filter((copy, i) =>
        track.clips.some(clip => clip.id === selected[i].id)))})), ids: copies.map(clip => clip.id)};
}
// Clipboard offsets use original timeline coordinates; each clip retains its
// immutable source revision and the track to which it belongs.
function copy(tracks, ids) {
    const range = bounds(tracks, ids);
    if (!range) return null;
    const entries = [];
    for (const track of tracks)
        for (const clip of track.clips)
            if (ids.includes(clip.id))
                entries.push({trackId: track.id, clip: JSON.parse(JSON.stringify(clip))});
    return {start: range.start, duration: range.end - range.start, entries: entries};
}
function paste(tracks, clipboard, position, newId, clipLimit) {
    if (!clipboard || !clipboard.entries.length) return {error: "selection"};
    if (tracks.reduce((sum, track) => sum + track.clips.length, 0) + clipboard.entries.length > clipLimit)
        return {error: "capacity"};
    const start = Math.round(position);
    if (start < 0 || start + clipboard.duration > 14400000) return {error: "duration"};
    if (clipboard.entries.some(entry => !tracks.some(track => track.id === entry.trackId)))
        return {error: "clipboardTrack"};
    const copies = clipboard.entries.map(entry => ({trackId: entry.trackId,
        clip: Object.assign({}, entry.clip, {id: newId(),
            timelineStartMillis: start + entry.clip.timelineStartMillis - clipboard.start})}));
    return {tracks: tracks.map(track => Object.assign({}, track, {
        clips: track.clips.concat(copies.filter(entry => entry.trackId === track.id).map(entry => entry.clip))
    })), ids: copies.map(entry => entry.clip.id)};
}
function split(tracks, ids, position, newId, clipLimit) {
    let added = 0;
    for (const clip of clips(tracks, ids)) if (Editing.split(clip, position)) ++added;
    if (!added) return {error: "split"};
    if (tracks.reduce((sum, track) => sum + track.clips.length, 0) + added > clipLimit) return {error: "capacity"};
    const selected = [];
    const result = tracks.map(track => {
        const next = [];
        for (const clip of track.clips) {
            if (!ids.includes(clip.id)) { next.push(clip); continue; }
            const halves = Editing.split(clip, position);
            if (!halves) { selected.push(clip.id); next.push(clip); continue; }
            halves[1].id = newId();
            selected.push(halves[0].id, halves[1].id);
            next.push(halves[0], halves[1]);
        }
        return Object.assign({}, track, {clips: next});
    });
    return {tracks: result, ids: selected};
}
function remove(tracks, ids) {
    const result = tracks.map(track => Object.assign({}, track, {clips: track.clips.filter(clip => !ids.includes(clip.id))}));
    return result.some(track => track.clips.length) ? {tracks: result, ids: []} : {error: "empty"};
}
function moveTracks(tracks, ids, delta) {
    if (tracks.some((track, index) => track.clips.some(clip => ids.includes(clip.id)) && (index + delta < 0 || index + delta >= tracks.length))) return {error: "track"};
    const result = tracks.map(track => Object.assign({}, track, {clips: track.clips.filter(clip => !ids.includes(clip.id))}));
    tracks.forEach((track, index) => track.clips.filter(clip => ids.includes(clip.id)).forEach(clip => result[index + delta].clips.push(clip)));
    return {tracks: result, ids: ids};
}
function ranges(tracks, ids) {
    const sorted = clips(tracks, ids).map(clip => ({start: clip.timelineStartMillis, end: Editing.end(clip)})).sort((a,b) => a.start - b.start);
    const result = [];
    for (const range of sorted) {
        const last = result[result.length - 1];
        if (last && range.start <= last.end) last.end = Math.max(last.end, range.end);
        else result.push(range);
    }
    return result;
}
function cutRange(clip, range, newId) {
    if (Editing.end(clip) <= range.start) return [clip];
    const removed = range.end - range.start;
    if (clip.timelineStartMillis >= range.end) return [Object.assign({}, clip, {timelineStartMillis: clip.timelineStartMillis - removed})];
    const result = [];
    if (clip.timelineStartMillis < range.start) result.push(Editing.fitFades(Object.assign({}, clip, {
        sourceEndMillis: clip.sourceStartMillis + range.start - clip.timelineStartMillis, fadeOutMillis: 0})));
    if (Editing.end(clip) > range.end) result.push(Editing.fitFades(Object.assign({}, clip, {
        id: result.length ? newId(clip.id) : clip.id,
        sourceStartMillis: clip.sourceStartMillis + range.end - clip.timelineStartMillis,
        timelineStartMillis: range.start, fadeInMillis: 0})));
    return result;
}
function rippleRanges(tracks, removed, newId, clipLimit, selectedIds) {
    if (!removed.length) return {error: "selection"};
    const clipOrigins = new Map();
    function splitId(parentId) {
        const id = newId();
        clipOrigins.set(id, clipOrigins.get(parentId) || parentId);
        return id;
    }
    const result = tracks.map(track => {
        if (selectedIds && !track.clips.some(clip => selectedIds.includes(clip.id))) return track;
        let remaining = track.clips;
        // Descending order keeps every range in the original document coordinate.
        for (let i = removed.length - 1; i >= 0; --i) remaining = remaining.reduce((all, clip) => all.concat(cutRange(clip, removed[i], splitId)), []);
        return Object.assign({}, track, {clips: remaining});
    });
    const count = result.reduce((sum, track) => sum + track.clips.length, 0);
    return count === 0 ? {error: "empty"} : count > clipLimit ? {error: "capacity"}
        : {tracks: result, clipOrigins: clipOrigins, ids: [], position: removed[0].start};
}

function ripple(tracks, ids, newId, clipLimit) {
    return rippleRanges(tracks, ranges(tracks, ids), newId, clipLimit, ids);
}

function relocatedTime(time, removed) {
    let shift = 0;
    for (const range of removed) {
        if (time <= range.start) break;
        shift += Math.min(time, range.end) - range.start;
    }
    return time - shift;
}

function inRemovedTime(time, removed) {
    return removed.some(range => time >= range.start && time < range.end);
}

function rippleAutomation(strip, removed) {
    const lane = strip.volumeAutomation;
    if (!lane || !lane.points.length) return strip;
    const points = new Map();
    for (const point of lane.points) {
        if (!inRemovedTime(point.timelineMillis, removed))
            points.set(relocatedTime(point.timelineMillis, removed), point.gainCentibels);
    }
    // Preserve both sides of an automation discontinuity at a join. Keyframe
    // time is integer milliseconds, so use the last surviving millisecond.
    for (const range of removed) {
        for (const edge of [range.start - 1, range.end]) {
            if (edge >= 0 && !inRemovedTime(edge, removed))
                points.set(relocatedTime(edge, removed), Math.round(Automation.gainAt(lane.points, edge, "timelineMillis")));
        }
    }
    const mapped = Array.from(points, ([timelineMillis, gainCentibels]) => ({timelineMillis, gainCentibels}));
    mapped.sort((a, b) => a.timelineMillis - b.timelineMillis);
    return Object.assign({}, strip, {volumeAutomation: Object.assign({}, lane, {points: mapped})});
}

function rippleProject(document, intervals, newId, clipLimit, automationLimit) {
    const removed = intervals.slice().sort((a, b) => a.start - b.start);
    const result = rippleRanges(document.tracks, removed, newId, clipLimit, null);
    if (result.error) return result;
    result.tracks = result.tracks.map(track => rippleAutomation(track, removed));
    result.buses = (document.buses || []).map(bus => rippleAutomation(bus, removed));
    if ([...result.tracks, ...result.buses].some(strip => strip.volumeAutomation && strip.volumeAutomation.points.length > automationLimit))
        return {error: "automationCapacity"};
    result.markers = [];
    for (const marker of document.markers || []) {
        const startMillis = relocatedTime(marker.startMillis, removed);
        if (Number.isInteger(marker.endMillis)) {
            const endMillis = relocatedTime(marker.endMillis, removed);
            if (endMillis > startMillis) result.markers.push(Object.assign({}, marker, {startMillis, endMillis}));
        } else if (!inRemovedTime(marker.startMillis, removed)) {
            result.markers.push(Object.assign({}, marker, {startMillis}));
        }
    }
    return result;
}
