.pragma library

// Compile one reviewed transition into ordinary clips and inserts. The dry
// dialogue keeps its source and timeline positions. The two return layers
// share its pinned Original, with separate envelopes before their inserts.
function project(assembly, plan, newId, titles) {
    const next = assembly.copyAssembly(assembly.document);
    const find = id => {
        for (const track of next.tracks) {
            const clip = track.clips.find(item => item.id === id);
            if (clip)
                return {track, clip};
        }
        return null;
    };
    const voice = find(plan.dialogue_clip_id);
    const roomTone = find(plan.room_tone_clip_id);
    const hallTone = plan.hall_tone ? find(plan.hall_tone.clip_id) : null;
    const source = (next.clipSources || []).find(item => item.clipId === plan.dialogue_clip_id);
    if (!source || !voice || !roomTone || (plan.hall_tone && !hallTone))
        return null;

    const {start_ms: start, opening_ms: opening, arrival_ms: arrival, end_ms: end} = plan;
    const entry = Math.min(120, Math.floor((opening - start) / 2));
    const exit = Math.min(220, Math.floor((end - arrival) / 2));
    const distance = Math.pow(10, plan.far_gain_centibels / 2000);
    const wallMix = plan.wall_percent / 100;
    const dryBehindWall = distance * (1 - wallMix);
    const dry = progress => centibels(1 + (dryBehindWall - 1) * progress);
    envelope(voice.clip, [
        ...ramp(start, start + entry, mix => dry(mix)),
        ...ramp(opening, arrival, mix => dry(1 - mix))
    ]);
    bedEnvelope(roomTone.clip, opening, arrival, end, exit, plan.room_tone_gain_centibels);
    if (hallTone)
        bedEnvelope(hallTone.clip, opening, arrival, end, exit, plan.hall_tone.gain_centibels);

    const wall = layerClip(voice.clip, newId(), start, arrival, entry, arrival - opening,
        centibels(distance * wallMix));
    const room = layerClip(voice.clip, newId(), opening, end, arrival - opening, exit,
        plan.room_return_centibels);
    next.tracks.push(
        returnTrack(voice.track, newId(), titles.wall, wall, [
            {kind: "equalizer", enabled: true, lowCentibels: 0, midCentibels: -850, midHertz: 2200, highCentibels: -1200},
            {kind: "equalizer", enabled: true, lowCentibels: 0, midCentibels: -500, midHertz: 3900, highCentibels: -900}
        ]),
        returnTrack(voice.track, newId(), titles.room, room, [
            {kind: "reverb", enabled: true, mixPercent: 100, decayMillis: plan.room_decay_ms, preDelayMillis: 18}
        ])
    );
    next.clipSources = next.clipSources.concat([
        Object.assign({}, source, {clipId: wall.id}),
        Object.assign({}, source, {clipId: room.id})
    ]);
    return next;
}

function centibels(amplitude) {
    return Math.round(2000 * Math.log10(amplitude));
}

function ramp(start, end, gain) {
    const points = [];
    for (let index = 0; index <= 16; ++index) {
        const progress = index / 16;
        const smooth = progress * progress * (3 - 2 * progress);
        points.push({time: Math.round(start + (end - start) * progress), gain: gain(smooth)});
    }
    return points;
}

function envelope(clip, points) {
    clip.gainEnvelope = {enabled: true, points: points.map(point => ({
        sourceMillis: clip.sourceStartMillis + point.time - clip.timelineStartMillis,
        gainCentibels: Math.round(point.gain)
    }))};
}

function bedEnvelope(clip, opening, arrival, end, exit, gain) {
    envelope(clip, [
        ...ramp(opening, arrival, progress => gain * progress),
        ...ramp(end - exit, end, progress => gain * (1 - progress))
    ]);
}

function layerClip(template, id, start, end, fadeIn, fadeOut, gain) {
    const sourceStartMillis = template.sourceStartMillis + start - template.timelineStartMillis;
    return Object.assign({}, template, {
        id, sourceStartMillis, sourceEndMillis: sourceStartMillis + end - start,
        timelineStartMillis: start, fadeInMillis: fadeIn, fadeOutMillis: fadeOut,
        fadeInCurve: "smooth", fadeOutCurve: "smooth",
        gainEnvelope: {enabled: true, points: [{sourceMillis: sourceStartMillis, gainCentibels: gain}]}
    });
}

function returnTrack(dryTrack, id, name, clip, inserts) {
    return {
        id, name, clips: [clip], inserts, sends: [], muted: false, solo: false,
        gainCentibels: dryTrack.gainCentibels, panPercent: dryTrack.panPercent
    };
}
