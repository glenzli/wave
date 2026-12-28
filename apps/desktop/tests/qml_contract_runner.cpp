#include "assembly_clip_waveform.hpp"
#include <QtQuickTest/quicktest.h>

int main(int argc, char** argv) {
    AssemblyClipWaveform::registerQmlType();
    return quick_test_main(argc, argv, "wave-qml", nullptr);
}
