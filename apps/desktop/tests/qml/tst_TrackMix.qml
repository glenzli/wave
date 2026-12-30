import QtQuick
import QtQuick.Controls
import QtTest
import EchoDesktop

TestCase {
    id: test
    name: "TrackMix"
    width: 700; height: 300
    visible: true
    when: windowShown
    property int adjustedDuration: 1300
    SoundAssemblyTrack {
        id: track
        width: 680
        track: ({id:"track",name:"Ambience",clips:[],gainCentibels:0,panPercent:0,muted:false,solo:false})
        trackIndex: 0
        pixelsPerSecond: 90
        playheadMillis: 0
        selectedClipId: ""
        canDeleteTrack: false
        sourceSpansForClip: function (clip, duration) {
            const end = clip.adjustmentRevisionId === 7 ? test.adjustedDuration : duration;
            return [{start: 0, end: end, sourceStart: 0, sourceEnd: end, silent: false}];
        }
    }
    SignalSpy { id: edits; target: track; signalName: "trackValueRequested" }
    SignalSpy { id: previews; target: track; signalName: "trackPreviewRequested" }
    SignalSpy { id: effects; target: track; signalName: "trackEffectsRequested" }
    SignalSpy { id: seeks; target: track; signalName: "seekRequested" }
    SignalSpy { id: selections; target: track; signalName: "clipSelected" }
    SignalSpy { id: contextMenus; target: track; signalName: "contextRequested" }
    function init() {
        edits.clear(); previews.clear(); seeks.clear(); effects.clear();
        selections.clear(); contextMenus.clear();
        track.pixelsPerSecond = 90;
        track.horizontalOffset = 0;
        track.laneInViewport = true;
        track.sourceAssets = [];
        test.adjustedDuration = 1300;
        track.track = {id:"track",name:"Ambience",clips:[],gainCentibels:0,panPercent:0,muted:false,solo:false};
    }
    function sliderInside(item) {
        for (const child of item.children) {
            if (child instanceof Slider) return child;
            const nested = sliderInside(child);
            if (nested) return nested;
        }
        return null;
    }
    function test_drag_auditions_without_history_then_commits_once_data() {
        return [{tag:"gain",name:"trackGain",key:"gainCentibels"}, {tag:"pan",name:"trackPan",key:"panPercent"}];
    }
    function test_drag_auditions_without_history_then_commits_once(data) {
        const field = findChild(track, data.name), slider = sliderInside(field);
        verify(slider !== null);
        const start = slider.leftPadding + slider.visualPosition * slider.availableWidth;
        mousePress(slider, start, slider.height / 2);
        mouseMove(slider, slider.width * 0.3, slider.height / 2, 30);
        mouseMove(slider, slider.width * 0.8, slider.height / 2, 30);
        compare(edits.count, 0); verify(previews.count > 0);
        compare(previews.signalArguments[0][1], data.key);
        mouseRelease(slider, slider.width * 0.8, slider.height / 2);
        compare(edits.count, 1); compare(edits.signalArguments[0][1], data.key);
        compare(track.track[data.key], 0);
    }
    function test_keyboard_commits_immediately() {
        const slider = sliderInside(findChild(track,"trackPan"));
        slider.forceActiveFocus(); keyClick(Qt.Key_Right);
        compare(edits.count, 1); compare(previews.count, 1);
        compare(edits.signalArguments[0][2], 1);
    }

    function test_precision_readout_commits_once_and_escape_preserves_gain() {
        const field = findChild(track, "trackGain");
        const readout = findChild(field, "faderReadout");
        mouseClick(readout);
        tryVerify(() => findChild(readout, "faderValueEditor") !== null);
        const entry = findChild(readout, "faderValueEditor");
        entry.text = Number(-3.25).toLocaleString(Qt.locale(), "f", 2);
        keyClick(Qt.Key_Return);
        compare(edits.count, 1);
        compare(edits.signalArguments[0][1], "gainCentibels");
        compare(edits.signalArguments[0][2], -325);
        compare(previews.count, 0);
        track.track = Object.assign({}, track.track, {gainCentibels: -325});
        compare(field.valueText, "-3.25 dB");

        mouseClick(readout);
        const again = findChild(readout, "faderValueEditor");
        verify(again !== null);
        again.text = "4";
        keyClick(Qt.Key_Escape);
        compare(edits.count, 1);
        tryVerify(() => findChild(readout, "faderValueEditor") === null);
    }

    function test_track_effect_shortcut_and_menu_keyboard_actions() {
        const shortcut = findChild(track, "trackEffectsButton");
        mouseClick(shortcut);
        compare(effects.count, 1);
        compare(effects.signalArguments[0][0], 0);

        const trigger = findChild(track, "trackActionsButton");
        const menu = findChild(track, "trackCommandMenu");
        mouseClick(trigger);
        tryVerify(() => menu.opened);
        compare(menu.popupType, Popup.Item);
        verify(menu.itemAt(menu.count - 1).destructive);
        verify(!menu.itemAt(menu.count - 1).enabled);
        mouseMove(track, track.headerWidth + 80, 4);
        menu.currentIndex = 0;
        menu.itemAt(0).forceActiveFocus(Qt.TabFocusReason);
        tryCompare(menu, "currentIndex", 0);
        keyClick(Qt.Key_Down);
        compare(menu.currentIndex, 1);
        keyClick(Qt.Key_Return);
        tryCompare(effects, "count", 2);
        tryVerify(() => !menu.opened);
    }

    function test_mute_and_solo_icons_keep_distinct_states_and_commands() {
        const mute = findChild(track, "track-muted-0");
        const solo = findChild(track, "track-solo-0");
        verify(mute.source.toString().endsWith("/speaker-muted.svg"));
        verify(solo.source.toString().endsWith("/headphones.svg"));
        verify(!mute.primary && !solo.primary);

        mouseClick(mute);
        compare(edits.count, 1);
        compare(edits.signalArguments[0][1], "muted");
        compare(edits.signalArguments[0][2], true);
        track.track = Object.assign({}, track.track, {muted: true});
        verify(mute.primary && !solo.primary);

        solo.forceActiveFocus(Qt.TabFocusReason);
        keyClick(Qt.Key_Space);
        compare(edits.count, 2);
        compare(edits.signalArguments[1][1], "solo");
        compare(edits.signalArguments[1][2], true);
        track.track = Object.assign({}, track.track, {muted: true, solo: true});
        verify(mute.primary && solo.primary);
    }
    function test_clips_and_clicks_use_the_inset_timeline_origin() {
        const clip = {
            id: "padded", assetId: "source", sourceRole: "material",
            timelineStartMillis: 1000, sourceStartMillis: 0, sourceEndMillis: 2000,
            fadeInMillis: 0, fadeOutMillis: 0
        };
        track.track = Object.assign({}, track.track, {clips: [clip]});
        const clipItem = findChild(track, "assemblyClip_padded");
        const timeZero = track.headerWidth + Theme.timelineEndPadding;
        compare(clipItem.mapToItem(track, 0, 0).x, timeZero + 90);
        mouseClick(track, timeZero - 4, 65);
        mouseClick(track, timeZero + 18, 65);
        compare(seeks.count, 2);
        compare(seeks.signalArguments[0][0], 0);
        compare(seeks.signalArguments[1][0], 200);

        const moved = Object.assign({}, clip, {timelineStartMillis: 1500});
        track.track = Object.assign({}, track.track, {clips: [moved]});
        compare(findChild(track, "assemblyClip_padded"), clipItem);
        compare(clipItem.mapToItem(track, 0, 0).x, timeZero + 135);
    }

    function test_overview_clip_keeps_selection_and_context_menu() {
        const clip = {id: "overview", assetId: "source", timelineStartMillis: 1000,
            sourceStartMillis: 0, sourceEndMillis: 500, adjustmentRevisionId: 0,
            fadeInMillis: 0, fadeOutMillis: 0};
        track.sourceAssets = [{id: "source", durationMillis: 2000}];
        track.pixelsPerSecond = 10;
        track.track = Object.assign({}, track.track, {clips: [clip]});
        tryVerify(() => findChild(track, "assemblyClip_overview") !== null);
        const item = findChild(track, "assemblyClip_overview");
        compare(item.width, 5);
        compare(findChild(item, "assemblyWaveform"), null);
        mouseClick(item, 2, 35);
        compare(selections.signalArguments[0][1], "overview");
        mouseClick(item, 2, 35, Qt.RightButton);
        compare(contextMenus.count, 1);
        track.pixelsPerSecond = 90;
        compare(findChild(track, "assemblyClip_overview"), item);
        const waveform = findChild(item, "assemblyWaveform");
        verify(waveform !== null);
        compare(waveform.width, 64);
        track.pixelsPerSecond = 104;
        compare(findChild(item, "assemblyWaveform"), waveform);
        compare(waveform.width, 64);
        compare(waveform.mapToItem(item, 64, 0).x, 52);
        compare(waveform.viewEndRatio, 0.25);
        track.horizontalOffset = Theme.timelineEndPadding + 124;
        compare(item.visibleWidth, 32);
        verify(Math.abs(waveform.viewStartRatio - (20 * 1000 / 104 / 2000)) < 0.000001);
        compare(waveform.viewEndRatio, 0.25);
        compare(waveform.width, 32);
        track.laneInViewport = false;
        tryVerify(() => findChild(track, "assemblyClip_overview") === null);
        track.laneInViewport = true;
        tryVerify(() => findChild(track, "assemblyClip_overview") !== null);
    }

    function test_adjusted_source_geometry_tracks_the_current_lookup() {
        const clip = {id: "adjusted", assetId: "source", timelineStartMillis: 0,
            sourceStartMillis: 0, sourceEndMillis: 800, adjustmentRevisionId: 7,
            fadeInMillis: 0, fadeOutMillis: 0};
        track.sourceAssets = [{id: "source", durationMillis: 3000}];
        track.track = Object.assign({}, track.track, {clips: [clip]});
        const item = findChild(track, "assemblyClip_adjusted");
        compare(item.originalDuration, 3000);
        compare(item.sourceDuration, 1300);
        test.adjustedDuration = 1800;
        tryCompare(item, "sourceDuration", 1800);
        compare(findChild(track, "assemblyClip_adjusted"), item);
    }
}
