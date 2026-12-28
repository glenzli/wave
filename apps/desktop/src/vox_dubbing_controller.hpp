//! Qt projection of Wave's private Vox task service; owns launch and review copies.
#pragma once

#include <QObject>
#include <QTemporaryDir>
#include <QUrl>
#include <QVariantList>
#include <QVariantMap>

namespace echo::desktop {
struct LibrarySession;
}

class VoxDubbingController final : public QObject {
    Q_OBJECT
  public:
    explicit VoxDubbingController(
        const echo::desktop::LibrarySession& session,
        QObject* parent = nullptr
    );
    Q_INVOKABLE QVariantMap create(const QVariantMap& spec);
    Q_INVOKABLE QVariantMap tasks(const QString& project) const;
    Q_INVOKABLE QVariantMap launch(const QString& requestId) const;
    Q_INVOKABLE QVariantMap reference(const QString& requestId, bool publish) const;
    Q_INVOKABLE QVariantMap cancel(const QString& requestId) const;
    Q_INVOKABLE QVariantMap review(const QVariantMap& selection);
    Q_INVOKABLE QVariantMap apply(const QVariantMap& spec) const;
    Q_INVOKABLE QString localPath(const QUrl& url) const;

  private:
    const echo::desktop::LibrarySession& session_;
    QString taskHome_;
    QTemporaryDir preview_;
    static QVariantMap error(const QString& detail);
};
