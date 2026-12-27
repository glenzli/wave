//! Preview and apply a local speed change to a pinned assembly clip.
#pragma once

#include <QObject>
#include <QString>
#include <QVariantMap>
#include <memory>
#include <thread>

class DesktopBackend;
class QTemporaryDir;

class ClipSpeedController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool applying READ applying NOTIFY stateChanged)
    Q_PROPERTY(QString candidatePath READ candidatePath NOTIFY stateChanged)
    Q_PROPERTY(QString errorText READ errorText NOTIFY stateChanged)

  public:
    explicit ClipSpeedController(DesktopBackend& backend, QObject* parent = nullptr);
    ~ClipSpeedController() override;

    bool busy() const {
        return busy_;
    }
    bool applying() const {
        return applying_;
    }
    QString candidatePath() const {
        return candidate_;
    }
    QString errorText() const {
        return error_;
    }

    Q_INVOKABLE void
    prepare(const QString& assembly, qint64 revision, const QString& clip, int percent);
    Q_INVOKABLE void apply(const QString& title);
    Q_INVOKABLE void cancel();

  signals:
    void stateChanged();
    void auditionReady();
    void applied(const QVariantMap& revision);

  private:
    DesktopBackend& backend_;
    std::jthread worker_;
    std::unique_ptr<QTemporaryDir> directory_;
    QString assembly_, clip_, candidate_, sha256_, error_;
    qint64 revision_ = 0;
    int percent_ = 100;
    quint64 generation_ = 0;
    bool busy_ = false;
    bool applying_ = false;
};
