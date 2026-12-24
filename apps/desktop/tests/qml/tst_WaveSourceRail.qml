import QtQuick
import QtTest
import EchoDesktop

TestCase {
    name: "WaveSourceRail"
    width: 230
    height: 280
    visible: true
    when: windowShown

    WaveSourceRail {
        id: rail
        anchors.fill: parent
        selectedSourceId: "first"
        sources: [
            {id: "first", sourceTitle: "Room tone", durationMillis: 8200},
            {id: "second", sourceTitle: "Closing take", durationMillis: 15800}
        ]
    }

    SignalSpy { id: selection; target: rail; signalName: "sourceRequested" }
    SignalSpy { id: imports; target: rail; signalName: "importRequested" }
    SignalSpy { id: recordings; target: rail; signalName: "recordRequested" }
    SignalSpy { id: generation; target: rail; signalName: "generateRequested" }

    function test_navigation_preserves_the_source_identity() {
        const first = findChild(rail, "waveSource-first");
        const second = findChild(rail, "waveSource-second");
        verify(first.selected);
        mouseClick(second);
        compare(selection.count, 1);
        compare(selection.signalArguments[0][0], "second");
    }

    function test_source_intake_actions_are_available_in_the_rail() {
        mouseClick(findChild(rail, "openAudioButton"));
        mouseClick(findChild(rail, "recordAudioButton"));
        mouseClick(findChild(rail, "generateMaterialButton"));
        compare(imports.count, 1);
        compare(recordings.count, 1);
        compare(generation.count, 1);
    }
}
