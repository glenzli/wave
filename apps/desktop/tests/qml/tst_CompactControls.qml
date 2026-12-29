import QtQuick
import QtTest
import EchoDesktop

TestCase {
    id: testCase
    name: "CompactControls"
    when: windowShown
    visible: true
    width: 300
    height: 140

    EchoSwitch {
        id: compactSwitch
        x: 12
        y: 12
        accessibleName: "Low cut"
        onToggled: value => checked = value
    }
    EchoSegmentedControl {
        id: modes
        x: 12
        y: 42
        model: ["Waveform", "Spectral repair"]
        onActivated: index => currentIndex = index
    }
    EchoParameterSlider {
        id: parameter
        x: 12
        y: 78
        width: 258
        label: "Frequency"
        valueText: "80 Hz"
    }
    EchoCheckBox { id: compactCheck; x: 116; y: 12; text: "Bypass" }
    EchoButton { id: applyButton; x: 220; y: 42; text: "Apply" }
    EchoIconButton { id: selectionButton; x: 220; y: 12; selected: true }
    SignalSpy { id: switchEvents; target: compactSwitch; signalName: "toggled" }

    function test_switch_has_keyboard_and_pointer_targets() {
        compare(compactSwitch.width, 32);
        compare(compactSwitch.height, 24);
        mouseClick(compactSwitch, 2, 2);
        compare(switchEvents.count, 1);
        verify(compactSwitch.checked);
        verify(compactSwitch.activeFocus);
        keyClick(Qt.Key_Space);
        compare(switchEvents.count, 2);
        verify(!compactSwitch.checked);
        compactSwitch.enabled = false;
        mouseClick(compactSwitch);
        compare(switchEvents.count, 2);
        verify(!compactSwitch.checked);
        compactSwitch.enabled = true;
    }

    function test_compact_inputs_do_not_expand_the_toolbar() {
        compare(parameter.height, 28);
        compare(compactCheck.height, 28);
        compare(modes.height, 28);
        const spectral = findChild(modes, "segmentedChoice-1");
        spectral.forceActiveFocus();
        keyClick(Qt.Key_Space);
        compare(modes.currentIndex, 1);
    }

    function test_button_roles_keep_compact_targets_and_distinct_states() {
        mouseMove(testCase, 4, 4);
        compare(applyButton.height, 32);
        compare(applyButton.background.color, Theme.primaryControl);
        compare(applyButton.contentItem.renderType, Theme.controlTextRenderType);
        compare(selectionButton.width, 28);
        compare(selectionButton.height, 28);
        compare(selectionButton.iconSize, 17);
        tryCompare(selectionButton.background, "color", Theme.selectedControlSurface);
        mouseMove(selectionButton, 12, 12);
        tryCompare(selectionButton.background, "color", Theme.selectedControlHover);
        mousePress(selectionButton, 12, 12);
        tryCompare(selectionButton.background, "color", Theme.selectedControlPressed);
        mouseRelease(selectionButton, 12, 12);
        tryCompare(selectionButton.background, "color", Theme.selectedControlHover);
    }

    function test_graphite_switch_keeps_thumb_legible_in_both_appearances() {
        const originalMode = Theme.mode;
        const track = findChild(compactSwitch, "switchTrack");
        const thumb = findChild(compactSwitch, "switchThumb");
        mouseMove(testCase, 4, 4);
        for (const appearance of [Theme.AppearanceMode.Light, Theme.AppearanceMode.Dark]) {
            Theme.mode = appearance;
            compactSwitch.checked = false;
            tryCompare(track, "color", Theme.switchOffSurface);
            tryCompare(thumb, "x", 2);
            compare(track.width, 28);
            compare(track.height, 16);
            compactSwitch.checked = true;
            tryCompare(track, "color", Theme.primaryControl);
            tryCompare(thumb, "x", track.width - thumb.width - 2);
            verify(Math.abs(track.color.r - thumb.color.r) > 0.7);
            for (const color of [Theme.accent, Theme.selectedControlSurface, Theme.focusRing])
                verify(color.b <= color.r && color.b <= color.g);
        }
        compactSwitch.checked = false;
        Theme.mode = originalMode;
    }
}
