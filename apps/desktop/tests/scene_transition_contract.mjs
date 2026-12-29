import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import vm from "node:vm";

const engine = vm.createContext({});
const source = fs.readFileSync(new URL("../qml/WaveSceneTransition.js", import.meta.url), "utf8");
vm.runInContext(source.replace(".pragma library", ""), engine);

test("one scene projects ordinary clips with the same pinned source and intact unrelated tracks", () => {
    const tracks = ["voice", "room", "hall", "unrelated"].map(name => ({
        id: name, name, gainCentibels: -100, panPercent: 15,
        clips: [{
            id: name + "-clip", assetId: name + "-asset", adjustmentRevisionId: 9,
            timelineStartMillis: 500, sourceStartMillis: 750, sourceEndMillis: 16750,
            gainCentibels: -140, fadeInMillis: 40, fadeOutMillis: 80,
            panPercent: -10, gainEnvelope: {enabled: false, points: []}
        }]
    }));
    const sourcePin = {clipId: "voice-clip", path: "/synthetic-voice.wav", adjustmentRevisionId: 9};
    const doc = {tracks, clipSources: [sourcePin], master: {gainCentibels: 0}};
    const assembly = {document: doc, copyAssembly: structuredClone};
    const plan = {
        dialogue_clip_id: "voice-clip", room_tone_clip_id: "room-clip",
        hall_tone: {clip_id: "hall-clip", gain_centibels: -1200},
        start_ms: 1100, opening_ms: 5000, arrival_ms: 7000, end_ms: 12000,
        far_gain_centibels: -1000, wall_percent: 85, room_tone_gain_centibels: 700,
        room_return_centibels: -1700, room_decay_ms: 1100
    };
    let nextId = 0;
    const candidate = JSON.parse(JSON.stringify(engine.project(assembly, plan, () => String(++nextId), {
        wall: "Wall", room: "Return"
    })));
    assert.equal(candidate.tracks.length, 6);
    assert.deepEqual(candidate.tracks[3], doc.tracks[3]);
    assert.deepEqual(candidate.master, doc.master);
    assert.equal(doc.tracks[0].clips[0].gainEnvelope.enabled, false);
    assert.deepEqual(candidate.clipSources, [sourcePin, {...sourcePin, clipId: "1"}, {...sourcePin, clipId: "2"}]);
    const wall = candidate.tracks[4].clips[0];
    assert.equal(wall.sourceStartMillis, 1350);
    assert.equal(wall.sourceEndMillis, 7250);
    assert.equal(wall.timelineStartMillis, 1100);
    assert.equal(wall.fadeOutMillis, 2000);
    const wet = candidate.tracks[5].clips[0];
    assert.equal(wet.timelineStartMillis, 5000);
    assert.equal(wet.sourceEndMillis, 12250);
    assert.equal(candidate.tracks[5].inserts[0].mixPercent, 100);
    for (const track of candidate.tracks.slice(0, 3)) {
        const points = track.clips[0].gainEnvelope.points;
        assert.equal(points.at(0).gainCentibels, 0);
        assert.equal(points.at(-1).gainCentibels, 0);
        assert.ok(points.every((point, index) => index === 0 || points[index - 1].sourceMillis < point.sourceMillis));
    }
});
