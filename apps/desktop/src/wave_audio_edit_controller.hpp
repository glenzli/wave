//! Native bounded audio preparation and candidate review. Runtime execution and
//! immutable Catalog acceptance belong to the Rust bridge.
#pragma once
#include "echo-desktop-bridge/src/lib.rs.h"
#include <QFutureWatcher>
#include <QObject>
#include <QVariantList>
#include <QVariantMap>
#include <atomic>
#include <memory>

class QTemporaryDir;

class WaveAudioEditController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool running READ running NOTIFY stateChanged)
    Q_PROPERTY(bool accepting READ accepting NOTIFY stateChanged)
    Q_PROPERTY(bool stopping READ stopping NOTIFY stateChanged)
    Q_PROPERTY(QVariantMap details READ details NOTIFY stateChanged)
    Q_PROPERTY(QString error READ error NOTIFY stateChanged)
  public:
    explicit WaveAudioEditController(QString catalog, QObject* parent = nullptr);
    ~WaveAudioEditController() override;
    bool running() const {
        return running_;
    }
    bool accepting() const {
        return accepting_;
    }
    bool stopping() const {
        return stopping_;
    }
    QVariantMap details() const {
        return details_;
    }
    QString error() const {
        return error_;
    }
    Q_INVOKABLE void
    request(const QVariantMap& request, const QVariantMap& savedSource, const QString& endpoint);
    Q_INVOKABLE void requestPlan(
        const QVariantMap& request,
        const QVariantMap& savedSource,
        const QVariantMap& plan,
        const QVariantMap& savedAssembly,
        const QString& jobId,
        const QString& endpoint
    );
    Q_INVOKABLE void discard();
    Q_INVOKABLE void accept(const QString& placement, const QString& accompanimentName);
    Q_INVOKABLE bool requestDialogue(
        const QVariantList& jobs,
        const QVariantMap& savedAssembly,
        const QString& endpoint,
        const QString& reviewId = {}
    );
    Q_INVOKABLE QString savedDialogueReview(const QString& reviewId) const;
    Q_INVOKABLE bool keepDialogueReview(const QString& reviewId, const QVariantMap& state);
    Q_INVOKABLE void forgetDialogueReview(const QString& reviewId) const;
    Q_INVOKABLE bool acceptDialogue(const QVariantList& indices);
    Q_INVOKABLE QVariantMap
    dialoguePreview(const QVariantList& indices, const QVariantMap& savedAssembly) const;
  signals:
    void stateChanged();
    void accepted(const QVariantMap& result);
    void dialogueReviewKept();

  private:
    void startRequest(
        const QVariantMap& request,
        const QVariantMap& savedSource,
        const QString& endpoint,
        const QVariantMap& plan,
        const QVariantMap& savedAssembly,
        const QString& jobId
    );
    struct Candidate;
    struct Result {
        std::shared_ptr<Candidate> candidate;
        QVariantMap data;
        QString error;
    };
    QString catalog_, error_;
    QVariantMap details_;
    std::shared_ptr<Candidate> candidate_;
    std::shared_ptr<std::atomic_bool> dialogue_stop_;
    QFutureWatcher<Result> watcher_;
    bool running_ = false, accepting_ = false, stopping_ = false, keeping_ = false;
};
