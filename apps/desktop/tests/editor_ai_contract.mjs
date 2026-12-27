import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';
const transcript = vm.createContext({}), search=vm.createContext({}), assistant=vm.createContext({});
const automation = vm.createContext({});
assistant.Automation = automation;
for (const [file, context] of [['SoundTranscriptEditing', transcript], ['SoundSourceSearch', search],
    ['SoundAutomation', automation], ['WaveAssistantEdits', assistant]]) {
    vm.runInContext(fs.readFileSync(new URL(`../qml/${file}.js`, import.meta.url), 'utf8')
        .replace(/^\.(pragma|import).*$/gm, ''), context);
}
const plain=v=>JSON.parse(JSON.stringify(v));

test('gain auditions group by exact clip and reflect the final staged value', () => {
    const gain = (clip_id, value) => ({operation: 'clip_gain', clip_id, value});
    const proposal = {mode: 'multitrack', edits: [gain('clip-a', 300), gain('clip-b', -800), gain('clip-a', 100)]};
    assert.deepEqual(plain(assistant.batchClipGains(proposal)), [gain('clip-a', 100), gain('clip-b', -800)]);
    assert.deepEqual(plain(assistant.batchClipGains({...proposal, edits: [gain('clip-a', 0), gain('clip-a', 300)]})), []);
    assert.deepEqual(plain(assistant.batchClipGains({
        ...proposal, edits: [...proposal.edits, {operation: 'track_pan', track_id: 'dialogue', value: 0}],
    })), []);
});

test('AI volume points prepare a detached curve and publish a single edit', () => {
    const tracks = [{id: 'room', clips: []}, {id: 'voice', clips: []}];
    const assembly = {
        document: {tracks}, durationMillis: 4000, volumeAutomationPointLimit: 512, hasDocument: true,
        copyAssembly: plain,
        mutate(edit) { this.edits = 1 + (this.edits || 0); edit(this.document); }
    };
    const points = [[1000, 0], [1500, -600], [2500, -600], [3000, 0]].map(([start_ms, value]) => ({
        operation: 'track_volume_point', track_id: 'room', start_ms, value
    }));
    const candidate = assistant.projectAssembly(assembly, points);
    assert.equal(tracks[0].volumeAutomation, undefined);
    assert.deepEqual(plain(candidate.tracks[1]), tracks[1]);
    const curve = candidate.tracks[0].volumeAutomation.points;
    assert.equal(automation.gainAt(curve, 1250, 'timelineMillis'), -300);
    assert.equal(automation.gainAt(curve, 500, 'timelineMillis'), 0);
    assert.equal(automation.gainAt(curve, 3500, 'timelineMillis'), 0);
    assert.equal(assistant.applyAssembly(assembly, points), true);
    assert.equal(assembly.edits, 1);
    assert.equal(assistant.projectAssembly(assembly, [{...points[0], start_ms: 4001}]), null);
});
test('sentence selection retains source coordinates and clamps breathing margin to the current clip',()=>{
    assert.deepEqual(plain(transcript.bounds({start:21.2,end:23.5},80,21000,23000)),{start:21120,end:23000});
    assert.equal(transcript.bounds({start:1,end:2},80,3000,4000),null);
    assert.equal(transcript.bounds({start:NaN,end:2},80,0,4000),null);
    assert.equal(transcript.bounds({start:2,end:1},80,0,4000),null);
});
test('material search preserves literal priority, collection eligibility and late-result isolation',()=>{
    const eligible=[{id:'a',path:'Rain.wav'},{id:'b',path:'Forest.wav'},{id:'c',sourceTitle:'rain again'}];
    const hits=[{id:'b',score:0.9},{id:'foreign',score:1},{id:'a',score:0.5},{id:'b',score:0.4}];
    assert.deepEqual(plain(search.ranked(eligible,'rain',hits,'rain')).map(a=>a.id),['a','c','b']);
    assert.equal(search.ranked(eligible,'rain',hits,'rain')[2].semanticCandidate,true);
    assert.deepEqual(plain(search.ranked(eligible,'rain',hits,'old query')).map(a=>a.id),['a','c']);
    assert.equal(eligible[1].semanticCandidate,undefined);
});

test('aligned units retain repeated text and do not invent duration for a zero-length word',()=>{
    const units=plain(transcript.units([{words:[{text:'go',start:1,end:2},{text:'go',start:3,end:4},{text:'to',start:4,end:4}]}]));
    assert.deepEqual(units.map(u=>u.start),[1,3,4]);
    assert.deepEqual(plain(transcript.bounds(units[1],80,0,5000)),{start:2920,end:4080});
    assert.equal(transcript.bounds(units[2],80,0,5000),null);
});

test('phrase search spans complete aligned units in Chinese and English, retaining repeated matches',()=>{
    const entries=transcript.entries([{text:'Soft'},{text:'rain'},{text:'then'},{text:'soft'},{text:'rain'}]);
    assert.deepEqual(plain(transcript.filtered(entries,'soft rain',true)).map(s=>s.key),['text:0','text:1','text:3','text:4']);
    assert.deepEqual(plain(transcript.filtered(transcript.entries([{text:'慢'},{text:'慢'},{text:'走'}]),'慢慢',true)).map(s=>s.key),['text:0','text:1']);
    assert.equal(transcript.filtered(entries,'[',true).length,0); // literal, not regex
    assert.equal(transcript.filtered(transcript.entries([{text:'Soft rain falls.'}]),'RAIN',false).length,1);
});
test('speech gaps union overlapping evidence and retain source offset and edge padding',()=>{
    const words=[{text:'one',start:20,end:21},{text:'nested',start:20.5,end:20.8},{text:'two',start:22,end:23},{text:'three',start:23.2,end:24}];
    const gaps=plain(transcript.gaps(words,600,120));
    assert.equal(gaps.length,1);assert.equal(gaps[0].start,21.12);assert.equal(gaps[0].end,21.88);
    assert.deepEqual(plain(transcript.bounds(gaps[0],0,21500,23000)),{start:21500,end:21880});
    assert.equal(transcript.gaps(words,600,500).length,0);
});
test('uncertain timing blocks gap suggestions; no fabricated leading/trailing silence',()=>{
    for(const words of [[],[{text:'a',start:1,end:2}],[{text:'a',start:1,end:2},{text:'?',start:2.5,end:2.5},{text:'b',start:3,end:4}],[{text:'a',start:3,end:4},{text:'b',start:1,end:2}],[{text:'a',start:1,end:NaN}]]) assert.equal(transcript.gaps(words,200,0).length,0);
});

test('multitrack proposal identity tolerates transport moves and fences edits and ranges', () => {
    const assembly = {
        document: {id: 'project', revisionId: 7, tracks: [{id: 'track', clips: [{id: 'clip'}]}]},
        authoredJson: JSON.stringify,
        selectionCount: 1,
        selectedTrackIndex: 0,
        selectedClipIds: ['clip'],
        selectionBounds: {start: 0, end: 9000},
        timeSelection: {start: 500, end: 800},
        timelineEditSelection: {clip_id: 'clip', track_id: 'track', start_ms: 500, end_ms: 800},
        get selectedTimeRange() { return this.timeSelection; },
        get editingRange() { return this.timeSelection || this.selectionBounds; },
        durationMillis: 9000,
        playheadMillis: 500,
        hasDocument: true,
    };
    const read = expected => assistant.context({multitrack: true}, {}, assembly, 'selection', false, v => v, expected);
    const initial = read();
    assert.deepEqual(plain(initial.selection), {startMs: 500, endMs: 800});
    assembly.playheadMillis = 1200;
    assert.equal(read().base, initial.base);
    assert.equal(read().state.playheadMillis, 1200);
    assembly.timeSelection = {start: 500, end: 810};
    assert.notEqual(read().base, initial.base);
    assembly.timeSelection = {start: 500, end: 800};
    assembly.document.revisionId++;
    assert.notEqual(read().base, initial.base);

    assembly.timeSelection = null;
    const legacy = JSON.stringify(['multitrack', 'project', 8, JSON.stringify(assembly.document), 'selection',
        assembly.selectionBounds, assembly.timelineEditSelection, ['track'], ['clip'], 1200]);
    assert.equal(read(legacy).base, legacy);
    assembly.playheadMillis++;
    assert.notEqual(read(legacy).base, legacy);
});
