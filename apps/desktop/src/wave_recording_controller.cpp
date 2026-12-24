#include "wave_recording_controller.hpp"

#include <QAudioSource>
#include <QCoreApplication>
#include <QDataStream>
#include <QDateTime>
#include <QDir>
#include <QMediaDevices>
#include <QPermissions>
#include <QtEndian>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace {
constexpr qint64 oneHour = 3'600'000;
QString deviceId(const QAudioDevice& device) {
    return QString::fromLatin1(device.id().toHex());
}

QAudioFormat recordingFormat(const QAudioDevice& device) {
    const auto preferred = device.preferredFormat();
    if (preferred.isValid() && preferred.channelCount() <= 2 && preferred.sampleRate() >= 8000
        && preferred.sampleRate() <= 192000)
        return preferred;
    for (int rate : {48000, 44100, preferred.sampleRate()})
        for (int channels : {2, 1})
            for (auto sample : {QAudioFormat::Float, QAudioFormat::Int32, QAudioFormat::Int16}) {
                QAudioFormat candidate;
                candidate.setSampleRate(rate);
                candidate.setChannelCount(channels);
                candidate.setSampleFormat(sample);
                if (device.isFormatSupported(candidate))
                    return candidate;
            }
    return {};
}

template <class T> T sampleAt(const char* source) {
    T sample;
    std::memcpy(&sample, source, sizeof(sample));
    return sample;
}
qreal sampleMagnitude(QAudioFormat::SampleFormat format, const char* source) {
    switch (format) {
    case QAudioFormat::UInt8:
        return std::abs((qreal(sampleAt<quint8>(source)) - 128) / 128);
    case QAudioFormat::Int16:
        return std::abs(qreal(sampleAt<qint16>(source)) / 32768);
    case QAudioFormat::Int32:
        return std::abs(qreal(sampleAt<qint32>(source)) / 2147483648.0);
    case QAudioFormat::Float: {
        const auto value = sampleAt<float>(source);
        return std::isfinite(value) ? std::abs(qreal(value)) : 0;
    }
    default:
        return 0;
    }
}
} // namespace

WaveRecordingFile::WaveRecordingFile(const QString& path, QAudioFormat format) :
    file_(path), format_(format) {
    const auto frame = format_.bytesPerFrame();
    if (format_.isValid() && format_.channelCount() <= 2 && format_.sampleRate() >= 8000
        && format_.sampleRate() <= 192000 && frame > 0) {
        const qint64 maximum = std::min(
            qint64(std::numeric_limits<quint32>::max()) - 64,
            qint64(format_.sampleRate()) * frame * oneHour / 1000
        );
        limit_ = maximum - maximum % frame;
    }
    file_.setDirectWriteFallback(false);
}

QByteArray WaveRecordingFile::header() const {
    QByteArray result;
    QDataStream out(&result, QIODevice::WriteOnly);
    out.setByteOrder(QDataStream::LittleEndian);
    const bool floating = format_.sampleFormat() == QAudioFormat::Float;
    const auto channels = quint16(format_.channelCount());
    const auto rate = quint32(format_.sampleRate());
    const auto frame = quint16(format_.bytesPerFrame());
    const auto size = quint32(bytes_);
    out.writeRawData("RIFF", 4);
    out << quint32((floating ? 50 : 36) + size + size % 2);
    out.writeRawData("WAVEfmt ", 8);
    out << quint32(floating ? 18 : 16) << quint16(floating ? 3 : 1) << channels << rate
        << quint32(rate * frame) << frame << quint16(format_.bytesPerSample() * 8);
    if (floating) {
        out << quint16(0);
        out.writeRawData("fact", 4);
        out << quint32(4) << quint32(bytes_ / frame);
    }
    out.writeRawData("data", 4);
    out << size;
    return result;
}

bool WaveRecordingFile::open() {
    if (!limit_ || !file_.open(QIODevice::WriteOnly))
        return false;
    const auto data = header();
    return file_.write(data) == data.size();
}

qint64 WaveRecordingFile::remainingBytes() const {
    return limit_ - bytes_;
}

bool WaveRecordingFile::append(QByteArray input) {
    if (!file_.isOpen())
        return false;
    partial_.append(input);
    const int frame = format_.bytesPerFrame();
    const int sample = format_.bytesPerSample();
    const auto count =
        std::min<qint64>(partial_.size() - partial_.size() % frame, remainingBytes());
    if (!count)
        return true;
    QByteArray data = partial_.first(count);
    partial_.remove(0, count);
    if (remainingBytes() == count)
        partial_.clear();
    peak_ = 0;
    for (qint64 index = 0; index < count; index += sample) {
        char* value = data.data() + index;
        peak_ = std::max(peak_, sampleMagnitude(format_.sampleFormat(), value));
        if (QSysInfo::ByteOrder == QSysInfo::BigEndian && sample > 1)
            std::reverse(value, value + sample);
    }
    if (file_.write(data) != count)
        return false;
    bytes_ += count;
    return true;
}

qint64 WaveRecordingFile::durationMillis() const {
    if (!format_.isValid())
        return 0;
    return bytes_ * 1000 / (qint64(format_.sampleRate()) * format_.bytesPerFrame());
}

bool WaveRecordingFile::finish() {
    if (!hasFrames() || !file_.isOpen()) {
        file_.cancelWriting();
        return false;
    }
    if (bytes_ % 2 && file_.write("\0", 1) != 1) {
        file_.cancelWriting();
        return false;
    }
    const auto data = header();
    if (!file_.seek(0) || file_.write(data) != data.size()) {
        file_.cancelWriting();
        return false;
    }
    return file_.commit();
}

WaveRecordingController::WaveRecordingController(QObject* parent) : QObject(parent) {
    timer_.setInterval(50);
    connect(&timer_, &QTimer::timeout, this, &WaveRecordingController::drain);
}

WaveRecordingController::~WaveRecordingController() {
    if (source_) {
        source_->disconnect(this);
        source_->stop();
    }
}

void WaveRecordingController::refreshInputs() {
    if (recording_ || requesting_)
        return;
    devices_ = QMediaDevices::audioInputs();
    inputs_.clear();
    defaultInput_ = deviceId(QMediaDevices::defaultAudioInput());
    for (const auto& device : devices_)
        inputs_.append(QVariantMap{{"id", deviceId(device)}, {"name", device.description()}});
    emit stateChanged();
}

void WaveRecordingController::start(const QString& id) {
    if (recording_ || requesting_ || !candidate_.isEmpty())
        return;
    error_.clear();
    const QMicrophonePermission permission;
    const auto status = qApp->checkPermission(permission);
    if (status == Qt::PermissionStatus::Undetermined) {
        requesting_ = true;
        emit stateChanged();
        qApp->requestPermission(permission, this, [this, id](const QPermission& result) {
            requesting_ = false;
            if (result.status() == Qt::PermissionStatus::Granted)
                beginCapture(id);
            else {
                error_ = tr("Microphone access is required. Check system privacy settings.");
                emit stateChanged();
            }
        });
    } else if (status == Qt::PermissionStatus::Granted) {
        beginCapture(id);
    } else {
        error_ = tr("Microphone access is required. Check system privacy settings.");
        emit stateChanged();
    }
}

void WaveRecordingController::beginCapture(const QString& id) {
    const auto available = QMediaDevices::audioInputs();
    const auto found = std::find_if(available.begin(), available.end(), [&](const auto& device) {
        return deviceId(device) == id;
    });
    if (found == available.end()) {
        error_ = tr("The selected input is unavailable.");
        refreshInputs();
        return;
    }
    const auto format = recordingFormat(*found);
    if (!format.isValid()) {
        error_ = tr("No supported mono or stereo format is available.");
        emit stateChanged();
        return;
    }
    directory_ = std::make_unique<QTemporaryDir>(
        QDir::tempPath() + QStringLiteral("/wave-recording-XXXXXX")
    );
    if (!directory_->isValid()) {
        directory_.reset();
        error_ = tr("The temporary recording could not be created.");
        emit stateChanged();
        return;
    }
    const auto name = QStringLiteral("Recording-%1.wav")
                          .arg(QDateTime::currentDateTime().toString("yyyyMMdd-HHmmss"));
    const auto path = directory_->filePath(name);
    writer_ = std::make_unique<WaveRecordingFile>(path, format);
    if (!writer_->open()) {
        writer_.reset();
        directory_.reset();
        error_ = tr("The temporary recording could not be created.");
        emit stateChanged();
        return;
    }
    formatDescription_ = tr("%1 Hz · %2 ch · %3")
                             .arg(format.sampleRate())
                             .arg(format.channelCount())
                             .arg(
                                 format.sampleFormat() == QAudioFormat::Float
                                     ? tr("32-bit float")
                                     : tr("%1-bit PCM").arg(format.bytesPerSample() * 8)
                             );
    recording_ = true;
    paused_ = false;
    duration_ = 0;
    peak_ = 0;
    source_ = new QAudioSource(*found, format, this);
    input_ = source_->start();
    if (!input_ || source_->error() != QtAudio::NoError) {
        finish(tr("The audio input could not be started."));
        return;
    }
    connect(
        source_,
        &QAudioSource::stateChanged,
        this,
        [this, device = source_](QtAudio::State state) {
            if (recording_ && device && source_ == device && state == QtAudio::StoppedState)
                finish(tr("Recording stopped because the audio input became unavailable."));
        },
        Qt::QueuedConnection
    );
    connect(input_, &QIODevice::readyRead, this, &WaveRecordingController::drain);
    timer_.start();
    emit stateChanged();
    emit meterChanged();
}

void WaveRecordingController::drain() {
    if (!recording_ || !input_ || !writer_)
        return;
    const auto bytes = input_->readAll();
    if (!bytes.isEmpty() && !writer_->append(bytes)) {
        finish(tr("The recording could not be written."));
        return;
    }
    peak_ = bytes.isEmpty() || paused_ ? 0 : writer_->peak();
    duration_ = writer_->durationMillis();
    emit meterChanged();
    emit stateChanged();
    if (writer_->remainingBytes() == 0)
        finish(tr("The recording reached the one-hour or WAV size limit."));
}

void WaveRecordingController::togglePause() {
    if (!recording_ || !source_)
        return;
    if (!paused_) {
        drain();
        if (!recording_)
            return;
        source_->suspend();
        paused_ = true;
        peak_ = 0;
    } else {
        source_->resume();
        paused_ = false;
    }
    emit stateChanged();
    emit meterChanged();
}

void WaveRecordingController::stop() {
    if (!recording_)
        return;
    drain();
    if (recording_)
        finish({});
}

void WaveRecordingController::finish(const QString& error) {
    recording_ = false;
    paused_ = false;
    timer_.stop();
    if (input_)
        input_->disconnect(this);
    input_.clear();
    if (source_) {
        source_->disconnect(this);
        source_->stop();
        source_->deleteLater();
        source_.clear();
    }
    error_ = error;
    if (writer_ && writer_->finish()) {
        const auto files =
            QDir(directory_->path()).entryInfoList({QStringLiteral("*.wav")}, QDir::Files);
        if (!files.isEmpty())
            candidate_ = QUrl::fromLocalFile(files.first().absoluteFilePath());
    }
    if (candidate_.isEmpty()) {
        directory_.reset();
        if (error_.isEmpty())
            error_ = tr("No recording could be retained.");
    }
    writer_.reset();
    peak_ = 0;
    emit stateChanged();
    emit meterChanged();
}

void WaveRecordingController::discard() {
    if (recording_ || requesting_)
        return;
    candidate_.clear();
    directory_.reset();
    duration_ = 0;
    error_.clear();
    formatDescription_.clear();
    emit stateChanged();
}
