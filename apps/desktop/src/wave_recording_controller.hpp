//! Live, local microphone capture and a private WAV candidate. The candidate
//! remains disposable until the independent editor imports its own copy.
#pragma once

#include <QAudioDevice>
#include <QAudioFormat>
#include <QFile>
#include <QObject>
#include <QPointer>
#include <QSaveFile>
#include <QTemporaryDir>
#include <QTimer>
#include <QUrl>
#include <QVariantList>

#include <memory>

class QAudioSource;

// Writes complete interleaved frames to a bounded RIFF/WAVE file, preserving
// the device's native sample format (including 32-bit float).
class WaveRecordingFile {
  public:
    WaveRecordingFile(const QString& path, QAudioFormat format);
    bool open();
    bool append(QByteArray bytes);
    bool finish();
    qint64 durationMillis() const;
    qreal peak() const {
        return peak_;
    }
    qint64 remainingBytes() const;
    bool hasFrames() const {
        return bytes_ != 0;
    }

  private:
    QByteArray header() const;
    QSaveFile file_;
    QAudioFormat format_;
    QByteArray partial_;
    qint64 bytes_ = 0;
    qint64 limit_ = 0;
    qreal peak_ = 0;
};

class WaveRecordingController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList inputs READ inputs NOTIFY stateChanged)
    Q_PROPERTY(QString defaultInput READ defaultInput NOTIFY stateChanged)
    Q_PROPERTY(bool recording READ recording NOTIFY stateChanged)
    Q_PROPERTY(bool paused READ paused NOTIFY stateChanged)
    Q_PROPERTY(bool requesting READ requesting NOTIFY stateChanged)
    Q_PROPERTY(QUrl candidate READ candidate NOTIFY stateChanged)
    Q_PROPERTY(QString candidatePath READ candidatePath NOTIFY stateChanged)
    Q_PROPERTY(qint64 durationMillis READ durationMillis NOTIFY stateChanged)
    Q_PROPERTY(qreal peak READ peak NOTIFY meterChanged)
    Q_PROPERTY(QString formatDescription READ formatDescription NOTIFY stateChanged)
    Q_PROPERTY(QString error READ error NOTIFY stateChanged)

  public:
    explicit WaveRecordingController(QObject* parent = nullptr);
    ~WaveRecordingController() override;
    QVariantList inputs() const {
        return inputs_;
    }
    QString defaultInput() const {
        return defaultInput_;
    }
    bool recording() const {
        return recording_;
    }
    bool paused() const {
        return paused_;
    }
    bool requesting() const {
        return requesting_;
    }
    QUrl candidate() const {
        return candidate_;
    }
    QString candidatePath() const {
        return candidate_.toLocalFile();
    }
    qint64 durationMillis() const {
        return duration_;
    }
    qreal peak() const {
        return peak_;
    }
    QString formatDescription() const {
        return formatDescription_;
    }
    QString error() const {
        return error_;
    }
    Q_INVOKABLE void refreshInputs();
    Q_INVOKABLE void start(const QString& id);
    Q_INVOKABLE void stop();
    Q_INVOKABLE void togglePause();
    Q_INVOKABLE void discard();

  signals:
    void stateChanged();
    void meterChanged();

  private:
    void beginCapture(const QString& id);
    void drain();
    void finish(const QString& error);
    QVariantList inputs_;
    QList<QAudioDevice> devices_;
    QString defaultInput_, formatDescription_, error_;
    QUrl candidate_;
    std::unique_ptr<QTemporaryDir> directory_;
    std::unique_ptr<WaveRecordingFile> writer_;
    QPointer<QAudioSource> source_;
    QPointer<QIODevice> input_;
    QTimer timer_;
    qint64 duration_ = 0;
    qreal peak_ = 0;
    bool recording_ = false, paused_ = false, requesting_ = false;
};
