import QtQuick
import QtTest
import EchoDesktop

TestCase {
    name: "AssemblyClipWaveformRender"
    width: 240
    height: 140
    visible: true
    when: windowShown

    AssemblyClipWaveform {
        id: waveform
        x: 30
        y: 20
        width: 180
        height: 100
        fillColor: "red"
        centerLineColor: "transparent"
        levels: [{mins: [-0.9, -0.9, -0.1, -0.9], maxs: [0.9, 0.9, 0.1, 0.9]}]
    }

    function showsWaveformAt(x, y) {
        const image = grabImage(waveform);
        const pixel = image.pixel(Math.round(x * image.width / waveform.width),
            Math.round(y * image.height / waveform.height));
        return pixel.a > 0.5 && pixel.r - pixel.g > 0.5;
    }

    function test_visible_source_range_updates_the_envelope() {
        tryVerify(() => showsWaveformAt(20, 25));
        verify(!showsWaveformAt(118, 25));
        waveform.viewStartRatio = 0.5;
        tryVerify(() => !showsWaveformAt(20, 25));
        verify(showsWaveformAt(20, 50));
        verify(showsWaveformAt(160, 25));
    }
}
