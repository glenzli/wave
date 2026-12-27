#pragma once

#include <QFutureWatcher>
#include <QObject>
#include <QStringList>
#include <QVariantMap>
#include <atomic>
#include <memory>

// Locally measure pinned clip audio. Only time and numerical summaries leave this owner.
class DialogueAnalysis final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool running READ running NOTIFY runningChanged)
  public:
    explicit DialogueAnalysis(QObject* parent = nullptr);
    ~DialogueAnalysis() override;
    bool running() const {
        return static_cast<bool>(stop_);
    }
    Q_INVOKABLE bool
    measure(const QVariantMap& revision, const QStringList& clips, const QVariantMap& range);
    Q_INVOKABLE void cancel();

  signals:
    void finished(const QVariantList& measurements, const QString& error);
    void runningChanged();

  private:
    struct Result {
        QVariantList clips;
        QString error;
    };
    QFutureWatcher<Result> watcher_;
    std::shared_ptr<std::atomic_bool> stop_;
};
