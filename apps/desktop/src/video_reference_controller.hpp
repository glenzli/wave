//! A read-only picture reference driven by the existing audio timeline.
#pragma once

#include <QObject>
#include <QString>
#include <QUrl>
#include <QVariantMap>
#include <QVideoSink>
#include <memory>

class VideoReferenceController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QUrl source READ source NOTIFY stateChanged)
    Q_PROPERTY(QUrl editedVideoSource READ editedVideoSource NOTIFY editedVideoSourceChanged)
    Q_PROPERTY(QString fileName READ fileName NOTIFY stateChanged)
    Q_PROPERTY(QString errorText READ errorText NOTIFY stateChanged)
    Q_PROPERTY(bool ready READ ready NOTIFY stateChanged)

  public:
    explicit VideoReferenceController(QObject* parent = nullptr);
    ~VideoReferenceController() override;

    [[nodiscard]] QUrl source() const;
    [[nodiscard]] QUrl editedVideoSource() const;
    [[nodiscard]] QString fileName() const;
    [[nodiscard]] QString errorText() const;
    [[nodiscard]] bool ready() const;

    Q_INVOKABLE void setSource(const QUrl& source);
    Q_INVOKABLE void probeEditedMedia(const QString& path);
    Q_INVOKABLE void setVideoSink(QVideoSink* sink);
    Q_INVOKABLE void follow(qint64 position, bool playing);
    Q_INVOKABLE QVariantMap inspectDecodedFrame() const;

  signals:
    void stateChanged();
    void editedVideoSourceChanged();

  private:
    struct State;
    static constexpr auto unavailableFile =
        QT_TRANSLATE_NOOP("VideoReferenceController", "Choose an available local video file.");
    static constexpr auto openFailed =
        QT_TRANSLATE_NOOP("VideoReferenceController", "Wave could not open the reference video.");
    static constexpr auto missingPicture =
        QT_TRANSLATE_NOOP("VideoReferenceController", "The selected file has no playable picture.");
    static constexpr auto seekFailed = QT_TRANSLATE_NOOP(
        "VideoReferenceController",
        "Wave could not seek in the reference video."
    );

    void open();
    void close();
    void waitForMedia();
    void presentFrame();
    void synchronize();
    void seek(qint64 target);
    void fail(const char* message);

    std::unique_ptr<State> state_;
};
