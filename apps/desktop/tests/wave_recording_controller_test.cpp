// Validate the actual recording writer with simulated interleaved device data.
// Never request the user's microphone during a test.
#include "wave_recording_controller.hpp"

#include <QAudioFormat>
#include <QCoreApplication>
#include <QFile>
#include <QTemporaryDir>
#include <QtEndian>

#include <array>
#include <cassert>
#include <cstring>

namespace {
template <class Sample>
void testRecording(
    const QString& path,
    QAudioFormat::SampleFormat kind,
    int channels,
    Sample sample
) {
    QAudioFormat format;
    format.setSampleRate(48000);
    format.setChannelCount(channels);
    format.setSampleFormat(kind);
    WaveRecordingFile capture(path, format);
    assert(capture.open());
    QByteArray frame;
    for (int n = 0; n < channels; ++n)
        frame.append(reinterpret_cast<const char*>(&sample), sizeof(sample));
    QByteArray samples = frame.repeated(4800);
    // Deliberately split between samples in the first frame.
    assert(capture.append(samples.first(1)));
    assert(capture.append(samples.sliced(1)));
    assert(capture.durationMillis() == 100 && capture.peak() > .49 && capture.peak() <= .51);
    assert(capture.finish());
    QFile file(path);
    assert(file.open(QIODevice::ReadOnly));
    const QByteArray wav = file.readAll();
    assert(wav.first(4) == "RIFF");
    assert(qFromLittleEndian<quint32>(wav.constData() + 4) == wav.size() - 8);
    assert(wav.sliced(8, 8) == "WAVEfmt ");
    assert(qFromLittleEndian<quint16>(wav.constData() + 22) == channels);
    assert(qFromLittleEndian<quint32>(wav.constData() + 24) == 48000);
    const bool floating = kind == QAudioFormat::Float;
    assert(qFromLittleEndian<quint16>(wav.constData() + 20) == (floating ? 3 : 1));
    const auto offset = floating ? 58 : 44;
    assert(wav.sliced(offset - 8, 4) == "data");
    assert(qFromLittleEndian<quint32>(wav.constData() + offset - 4) == samples.size());
    assert(wav.size() == offset + samples.size());
    if (QSysInfo::ByteOrder == QSysInfo::LittleEndian)
        assert(wav.sliced(offset) == samples);
}
} // namespace
int main(int argc, char** argv) {
    QCoreApplication app(argc, argv);
    QTemporaryDir temporary;
    assert(temporary.isValid());
    testRecording(temporary.filePath("stereo.wav"), QAudioFormat::Int16, 2, qint16(16384));
    testRecording(temporary.filePath("pcm32.wav"), QAudioFormat::Int32, 1, qint32(1073741824));
    testRecording(temporary.filePath("float.wav"), QAudioFormat::Float, 2, .5f);
    testRecording(temporary.filePath("unsigned.wav"), QAudioFormat::UInt8, 1, quint8(192));
    QAudioFormat format;
    format.setChannelCount(1);
    format.setSampleRate(8000);
    format.setSampleFormat(QAudioFormat::UInt8);
    const auto emptyPath = temporary.filePath("empty.wav");
    WaveRecordingFile empty(emptyPath, format);
    assert(empty.open() && !empty.finish() && !QFile::exists(emptyPath));
    const auto oddPath = temporary.filePath("odd.wav");
    WaveRecordingFile odd(oddPath, format);
    assert(odd.open() && odd.append(QByteArray(3, char(192))) && odd.finish());
    QFile oddFile(oddPath);
    assert(oddFile.open(QIODevice::ReadOnly));
    const auto data = oddFile.readAll();
    assert(data.size() == 48 && qFromLittleEndian<quint32>(data.constData() + 40) == 3);
}
