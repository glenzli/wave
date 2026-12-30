import QtQuick
import QtQuick.Controls
import QtTest
import EchoDesktop

TestCase {
    id: test
    name: "EffectReachability"
    width: 720
    height: 490
    visible: true
    when: windowShown

    QtObject {
        id: modelWorkspace
        property var tracks: []
        property var buses: []
        property int writes: 0
        property bool insertAuditionActive: false
        property int insertAuditionIndex: -1
        property string insertAuditionRole: ""
        property bool insertAuditionPreparing: false
        property bool insertAuditionSwitching: false
        property var mixMeterPlayer: null
        property var motions: []
        readonly property int insertLimit: 8
        readonly property int busLimit: 8

        function setTrackValue(index, key, value) {
            const next = tracks.slice();
            next[index] = Object.assign({}, next[index], {[key]: value});
            tracks = next;
            ++writes;
        }
        function setBusValue(index, key, value) {
            const next = buses.slice();
            next[index] = Object.assign({}, next[index], {[key]: value});
            buses = next;
            ++writes;
        }
        function auditionInsert(role, bus, stripId, index) {
            insertAuditionActive = true;
            insertAuditionIndex = index;
            insertAuditionRole = role;
        }
        function stopInsertAudition() { insertAuditionActive = false; }
        function previewDynamicsInsert(bus, stripId, slot, node) {
            motions.push(node);
        }
        function editDynamicsInsert(bus, stripId, slot, node) {
            const strips = bus ? buses : tracks;
            const index = strips.findIndex(strip => strip.id === stripId);
            const inserts = strips[index].inserts.slice();
            inserts[slot] = node;
            if (bus) setBusValue(index, "inserts", inserts);
            else setTrackValue(index, "inserts", inserts);
        }
    }

    AssemblyMixInspector {
        id: mixer
        x: 382
        width: 330
        height: 390
        workspace: modelWorkspace
    }

    function init() {
        modelWorkspace.tracks = [{id: "voice", name: "Voice", inserts: []}];
        modelWorkspace.buses = [{id: "room", name: "Room", inserts: []}];
        modelWorkspace.writes = 0;
        modelWorkspace.motions = [];
        mixer.trackId = "voice";
        mixer.busId = "room";
        mixer.showBuses = false;
    }

    function cleanup() {
        findChild(mixer, "effectCatalogPopup").close();
        modelWorkspace.stopInsertAudition();
        mixer.loudnessOpen = false;
    }

    function test_loudness_source_follows_the_mixer_bus_or_master() {
        compare(mixer.loudnessTarget, -2);
        const toggle = findChild(mixer, "mixerLoudnessToggle");
        mouseClick(toggle);
        compare(mixer.loudnessTarget, -1);
        mixer.showBuses = true;
        compare(mixer.loudnessTarget, 0);
        const picker = findChild(mixer, "mixerLoudnessTarget");
        picker.activated(1);
        compare(mixer.loudnessTarget, -1);
        mouseClick(toggle);
        compare(mixer.loudnessTarget, -2);
        picker.activated(0);
    }

    function searchFor(text) {
        const button = findChild(mixer, "mixerAddInsert");
        verify(button.visible && button.enabled);
        mouseClick(button);
        const picker = findChild(mixer, "effectCatalogPopup");
        tryVerify(() => picker.opened);
        const search = findChild(picker.contentItem, "effectCatalogSearch");
        tryCompare(search, "activeFocus", true);
        for (const character of text)
            keyClick(character);
        const list = findChild(picker.contentItem, "effectCatalogList");
        tryCompare(list, "count", 1);
        return picker;
    }

    function test_search_enter_adds_and_exposes_the_effect_on_its_target() {
        const picker = searchFor("deesser");
        keyClick(Qt.Key_Return);
        tryVerify(() => !picker.opened);
        compare(modelWorkspace.writes, 1);
        compare(modelWorkspace.tracks[0].inserts[0].kind, "de_esser");
        compare(modelWorkspace.buses[0].inserts.length, 0);
        compare(mixer.openInsert, 0);

        const toggle = findChild(mixer, "mixerInsertEnabled-0");
        verify(toggle.checked);
        mouseClick(toggle);
        compare(modelWorkspace.writes, 2);
        compare(modelWorkspace.tracks[0].inserts[0].enabled, false);

        mixer.showBuses = true;
        const busPicker = searchFor("lpf");
        compare(busPicker.targetTitle, "Bus · Room");
        const effect = findChild(busPicker.contentItem, "effectChoice-low_pass");
        verify(effect.visible);
        mouseClick(effect, 30, effect.height / 2);
        tryVerify(() => !busPicker.opened);
        compare(modelWorkspace.writes, 3);
        compare(modelWorkspace.buses[0].inserts[0].kind, "low_pass");
        compare(modelWorkspace.tracks[0].inserts.length, 1);

        const capped = findChild(mixer, "mixerAddInsert");
        const inserts = Array(8).fill(modelWorkspace.buses[0].inserts[0]);
        modelWorkspace.setBusValue(0, "inserts", inserts);
        verify(capped.visible && !capped.enabled);
    }

    function test_escape_closes_search_and_returns_focus_to_the_invoker() {
        const picker = searchFor("rumble");
        const button = findChild(mixer, "mixerAddInsert");
        keyClick(Qt.Key_Escape);
        tryVerify(() => !picker.opened);
        tryCompare(button, "activeFocus", true);
        compare(modelWorkspace.writes, 0);
    }

    function test_dynamics_search_key_and_read_only_audition() {
        modelWorkspace.tracks = modelWorkspace.tracks.concat([{id: "music", name: "Music", inserts: []}]);
        searchFor("harshness");
        keyClick(Qt.Key_Return);
        compare(modelWorkspace.tracks[0].inserts[0].kind, "dynamic_eq");
        const qField = findChild(mixer, "mixerInsert-0-qHundredths-value");
        verify(qField.visible);
        qField.contentItem.forceActiveFocus();
        qField.contentItem.selectAll();
        for (const character of Number(2.35).toLocaleString(Qt.locale(), "f", 2))
            keyClick(character);
        keyClick(Qt.Key_Return);
        tryVerify(() => modelWorkspace.tracks[0].inserts[0].qHundredths === 235);

        mixer.showBuses = true;
        searchFor("ducking");
        keyClick(Qt.Key_Return);
        compare(modelWorkspace.buses[0].inserts[0].kind, "sidechain_compressor");
        const picker = findChild(mixer, "mixerInsertKeyTrack-0");
        const processed = findChild(mixer, "mixerInsertAuditionB-0");
        verify(!processed.enabled);
        picker.forceActiveFocus(Qt.TabFocusReason);
        keyClick(Qt.Key_Down);
        tryCompare(processed, "enabled", true);
        compare(modelWorkspace.buses[0].inserts[0].keyTrackId, "voice");

        const writes = modelWorkspace.writes;
        mouseClick(processed);
        compare(modelWorkspace.insertAuditionRole, "candidate");
        compare(modelWorkspace.writes, writes);
        modelWorkspace.tracks = modelWorkspace.tracks.filter(track => track.id !== "voice");
        tryCompare(processed, "enabled", false);
        compare(picker.selectionIndex, 0);
    }

    function findSlider(item) {
        if (item instanceof Slider) return item;
        for (const child of item.children) {
            const found = findSlider(child);
            if (found) return found;
        }
        return null;
    }

    function test_frequency_drag_previews_then_commits_once() {
        searchFor("harshness");
        keyClick(Qt.Key_Return);
        const fader = findChild(mixer, "mixerInsert-0-frequencyHertz-fader");
        const slider = findSlider(fader);
        const writes = modelWorkspace.writes;
        const frequency = modelWorkspace.tracks[0].inserts[0].frequencyHertz;
        const handle = slider.handle;
        mousePress(slider, handle.x + handle.width / 2, slider.height / 2);
        mouseMove(slider, slider.width * 0.27, slider.height / 2, 50);
        mouseMove(slider, slider.width * 0.46, slider.height / 2, 50);
        const previews = modelWorkspace.motions.length;
        const writesDuringDrag = modelWorkspace.writes;
        const frequencyDuringDrag = modelWorkspace.tracks[0].inserts[0].frequencyHertz;
        const heard = modelWorkspace.motions[previews - 1]?.frequencyHertz;
        mouseRelease(slider, slider.width * 0.46, slider.height / 2);
        verify(previews >= 2 && heard > 40 && heard < frequency);
        compare(writesDuringDrag, writes);
        compare(frequencyDuringDrag, frequency);
        compare(modelWorkspace.writes, writes + 1);
        compare(modelWorkspace.tracks[0].inserts[0].frequencyHertz, heard);
    }
}
