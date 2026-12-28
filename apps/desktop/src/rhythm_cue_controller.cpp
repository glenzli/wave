#include "rhythm_cue_controller.hpp"
#include "desktop_backend.hpp"
#include "echo-desktop-bridge/src/lib.rs.h"
#include "editor_recovery.hpp"
#include "rust/cxx.h"

#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QThreadPool>
#include <QtConcurrent>
#include <utility>

namespace {
QVariantMap bridgeResponse(
    const echo::desktop::LibrarySession& session,
    const std::string& home,
    const std::string& preview,
    const std::string& operation,
    const std::string& input,
    const echo::desktop::RhythmCueCancel& cancellation
) {
    try {
        const auto bytes =
            echo::desktop::wave_rhythm_cue(session, home, preview, operation, input, cancellation);
        return QJsonDocument::fromJson(
                   QByteArray(bytes.data(), static_cast<qsizetype>(bytes.size()))
        )
            .object()
            .toVariantMap();
    } catch (const rust::Error& failure) {
        return {
            {QStringLiteral("error"),
             RhythmCueController::tr("Rhythm cue: %1").arg(QString::fromUtf8(failure.what()))}
        };
    }
}

QStringList rhythmCandidates() {
    const auto override = qEnvironmentVariable("WAVE_RHYTHM_BINARY");
    if (!override.isEmpty())
        return {override};
    const auto home = QDir::homePath();
    return {
        home + "/Applications/Rhythm.app/Contents/MacOS/rhythm",
        QStringLiteral("/Applications/Rhythm.app/Contents/MacOS/rhythm"),
        home + "/lab/.rhythm-local-build/current-debug/Rhythm.app/Contents/MacOS/rhythm",
    };
}

bool compatible(const QString& program) {
    const QFileInfo executable(program);
    if (!executable.isAbsolute() || !executable.isFile() || !executable.isExecutable())
        return false;
    QProcess probe;
    probe.start(program, {QStringLiteral("--wave-capabilities")});
    if (!probe.waitForStarted(1000) || !probe.waitForFinished(2500)) {
        probe.kill();
        probe.waitForFinished(1000);
        return false;
    }
    const auto result = QJsonDocument::fromJson(probe.readAllStandardOutput()).object();
    return probe.exitStatus() == QProcess::NormalExit && probe.exitCode() == 0
           && result.value(QStringLiteral("wave_rhythm_cue")).toInt() == 1;
}
} // namespace

struct RhythmCueController::Transfer {
    QString name;
    std::shared_ptr<QTemporaryDir> directory;
    rust::Box<echo::desktop::RhythmCueCancel> cancellation =
        echo::desktop::wave_rhythm_cue_cancel_token();
    bool discard = false;
};

RhythmCueController::RhythmCueController(
    const echo::desktop::LibrarySession& session,
    const DesktopBackend& backend,
    QObject* parent
) :
    QObject(parent), session_(session), backend_(backend),
    taskHome_(
        QFileInfo(EditorRecovery::sessionHome() + QStringLiteral("-RhythmCues")).absoluteFilePath()
    ) {
    connect(&watcher_, &QFutureWatcher<QVariantMap>::finished, this, [this] {
        auto finished = std::exchange(transfer_, {});
        auto result = watcher_.result();
        if (finished->discard) {
            result = {{QStringLiteral("cancelled"), true}};
        } else if (
            finished->name == QStringLiteral("review") && !result.contains(QStringLiteral("error"))
        ) {
            preview_ = std::move(finished->directory);
        }
        emit transferChanged();
        emit transferFinished(finished->name, result);
    });
}

RhythmCueController::~RhythmCueController() {
    cancelReview();
    watcher_.waitForFinished();
}

QVariantMap RhythmCueController::command(const QString& operation, const QVariantMap& spec) {
    if (operation == QStringLiteral("review") || operation == QStringLiteral("apply"))
        return {{QStringLiteral("error"), tr("Start a Rhythm transfer to review or adopt stems.")}};
    const auto cancellation = echo::desktop::wave_rhythm_cue_cancel_token();
    auto result = bridgeResponse(
        session_,
        taskHome_.toStdString(),
        {},
        operation.toStdString(),
        QJsonDocument::fromVariant(spec).toJson(QJsonDocument::Compact).toStdString(),
        *cancellation
    );
    if (result.contains(QStringLiteral("error")))
        return result;
    if (operation == QStringLiteral("create")) {
        result.insert(
            QStringLiteral("reference_url"),
            QUrl::fromLocalFile(result.take(QStringLiteral("reference_path")).toString())
        );
    }
    if (operation == QStringLiteral("launch"))
        return launch(result.value(QStringLiteral("request_path")).toString());
    return result;
}

QVariantMap RhythmCueController::startTransfer(const QString& operation, const QVariantMap& spec) {
    const bool review = operation == QStringLiteral("review");
    if (transfer_ || (!review && operation != QStringLiteral("apply")))
        return {{QStringLiteral("error"), tr("Wait for the current Rhythm transfer to finish.")}};
    auto directory = preview_;
    if (review) {
        directory = std::shared_ptr<QTemporaryDir>(
            new QTemporaryDir(QDir::temp().filePath(QStringLiteral("wave-rhythm-review-XXXXXX"))),
            [](QTemporaryDir* retired) {
                // The last reference can be released by the GUI at dialog close.
                QThreadPool::globalInstance()->start(
                    [directory = std::unique_ptr<QTemporaryDir>(retired)]() mutable {
                        directory.reset();
                    }
                );
            }
        );
        if (!directory->isValid())
            return {{QStringLiteral("error"), tr("Cannot create a private Rhythm review folder.")}};
        preview_.reset();
    } else if (!directory) {
        return {{QStringLiteral("error"), tr("Review the Rhythm stems before adopting them.")}};
    }
    auto job = std::make_shared<Transfer>();
    job->name = operation;
    job->directory = std::move(directory);
    transfer_ = job;
    const auto input =
        QJsonDocument::fromVariant(spec).toJson(QJsonDocument::Compact).toStdString();
    watcher_.setFuture(
        QtConcurrent::run(
            [session = &session_, backend = &backend_, home = taskHome_.toStdString(), job, input] {
                auto result = bridgeResponse(
                    *session,
                    home,
                    job->directory->path().toStdString(),
                    job->name.toStdString(),
                    input,
                    *job->cancellation
                );
                if (job->name == QStringLiteral("apply")
                    && !result.contains(QStringLiteral("error"))) {
                    // This projection only reads the thread-safe session and builds values.
                    const auto revision = backend->soundAssemblyAtRevision(
                        result.value(QStringLiteral("project_id")).toString(),
                        result.value(QStringLiteral("revision_id")).toLongLong()
                    );
                    // Give QML one plain snapshot instead of converting the nested
                    // QVariant containers again in each lane binding.
                    result.insert(
                        QStringLiteral("revision_json"),
                        QString::fromUtf8(
                            QJsonDocument::fromVariant(revision).toJson(QJsonDocument::Compact)
                        )
                    );
                }
                return result;
            }
        )
    );
    emit transferChanged();
    return {{QStringLiteral("started"), true}};
}

QString RhythmCueController::transferName() const {
    return transfer_ ? transfer_->name : QString{};
}

void RhythmCueController::cancelReview() {
    if (transferName() != QStringLiteral("review"))
        return;
    transfer_->discard = true;
    transfer_->cancellation->cancel();
}

QVariantMap RhythmCueController::launch(const QString& path) const {
    for (const auto& executable : rhythmCandidates()) {
        if (!compatible(executable))
            continue;
        if (QProcess::startDetached(
                executable,
                {QStringLiteral("--wave-request"), path},
                QFileInfo(path).absolutePath()
            ))
            return {{QStringLiteral("launched"), true}};
        return {{QStringLiteral("error"), tr("Rhythm could not be opened.")}};
    }
    return {{QStringLiteral("error"), tr("Install a Rhythm build that supports Wave cues.")}};
}

void RhythmCueController::clearReview() {
    cancelReview();
    preview_.reset();
}

QString RhythmCueController::localPath(const QUrl& url) const {
    return url.toLocalFile();
}
