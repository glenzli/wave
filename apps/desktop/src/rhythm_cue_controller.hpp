#pragma once

#include <QFutureWatcher>
#include <QObject>
#include <QTemporaryDir>
#include <QUrl>
#include <QVariantMap>
#include <memory>

namespace echo::desktop {
struct LibrarySession;
}
class DesktopBackend;

class RhythmCueController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString transfer READ transferName NOTIFY transferChanged)
  public:
    explicit RhythmCueController(
        const echo::desktop::LibrarySession& session,
        const DesktopBackend& backend,
        QObject* parent = nullptr
    );
    ~RhythmCueController() override;
    Q_INVOKABLE QVariantMap command(const QString& operation, const QVariantMap& spec);
    Q_INVOKABLE QVariantMap startTransfer(const QString& operation, const QVariantMap& spec);
    Q_INVOKABLE void cancelReview();
    Q_INVOKABLE void clearReview();
    Q_INVOKABLE QString localPath(const QUrl& url) const;
    QString transferName() const;

  signals:
    void transferChanged();
    void transferFinished(const QString& operation, const QVariantMap& result);

  private:
    struct Transfer;
    QVariantMap launch(const QString& path) const;
    const echo::desktop::LibrarySession& session_;
    const DesktopBackend& backend_;
    QString taskHome_;
    std::shared_ptr<QTemporaryDir> preview_;
    std::shared_ptr<Transfer> transfer_;
    QFutureWatcher<QVariantMap> watcher_;
};
