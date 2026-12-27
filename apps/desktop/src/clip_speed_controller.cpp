#include "clip_speed_controller.hpp"
#include "clip_speed_render.hpp"
#include "desktop_backend.hpp"
#include "playback_adjustment_projection.hpp"

#include <QDebug>
#include <QDir>
#include <QMetaObject>
#include <QTemporaryDir>
#include <algorithm>

ClipSpeedController::ClipSpeedController(DesktopBackend& backend, QObject* parent) :
    QObject(parent), backend_(backend) {}

ClipSpeedController::~ClipSpeedController() {
    worker_.request_stop();
    if (worker_.joinable())
        worker_.join();
}

void ClipSpeedController::cancel() {
    if (applying_)
        return;
    ++generation_;
    worker_.request_stop();
    if (worker_.joinable())
        worker_.join();
    directory_.reset();
    candidate_.clear();
    sha256_.clear();
    error_.clear();
    busy_ = false;
    emit stateChanged();
}

void ClipSpeedController::prepare(
    const QString& assembly,
    qint64 revision,
    const QString& clip,
    int percent
) {
    if (busy_)
        return;
    cancel();
    const auto saved = backend_.soundAssembly(assembly);
    const auto sources = saved.value(QStringLiteral("clipSources")).toList();
    const auto selected = std::ranges::find_if(sources, [&](const auto& source) {
        return source.toMap().value(QStringLiteral("clipId")).toString() == clip;
    });
    QVariantMap clipData;
    for (const auto& track : saved.value(QStringLiteral("tracks")).toList()) {
        const auto clips = track.toMap().value(QStringLiteral("clips")).toList();
        const auto found = std::ranges::find_if(clips, [&](const auto& record) {
            return record.toMap().value(QStringLiteral("id")).toString() == clip;
        });
        if (found != clips.cend()) {
            clipData = found->toMap();
            break;
        }
    }
    if (saved.value(QStringLiteral("revisionId")).toLongLong() != revision
        || selected == sources.cend() || clipData.isEmpty()) {
        error_ = tr("This clip or project changed. Open the speed editor again.");
        emit stateChanged();
        return;
    }
    const auto source = selected->toMap();
    const auto adjustment = PlaybackAdjustmentProjection::fromAssetMap(source);
    const auto path = source.value(QStringLiteral("path")).toString();
    const auto start = clipData.value(QStringLiteral("sourceStartMillis")).toLongLong();
    const auto end = clipData.value(QStringLiteral("sourceEndMillis")).toLongLong();
    const auto duration = percent > 0 ? ((end - start) * 100 + percent / 2) / percent : 0;
    if (!adjustment || path.isEmpty() || end <= start || percent < 50 || percent > 200
        || percent == 100 || duration > 3'600'000) {
        error_ =
            tr("Choose a speed from 50% to 200% and a resulting duration of one hour or less.");
        emit stateChanged();
        return;
    }
    directory_ = std::make_unique<QTemporaryDir>(
        QDir::temp().filePath(QStringLiteral("wave-clip-speed-XXXXXX"))
    );
    if (!directory_->isValid()) {
        error_ = tr("Could not create the clip speed preview.");
        emit stateChanged();
        return;
    }
    const auto destination = directory_->filePath(QStringLiteral("preview.wav"));
    const auto generation = generation_;
    assembly_ = assembly;
    clip_ = clip;
    revision_ = revision;
    percent_ = percent;
    busy_ = true;
    emit stateChanged();
    worker_ = std::jthread(
        [this, generation, destination, path, start, end, percent, adjustment = *adjustment](
            std::stop_token stop
        ) {
            QByteArray sha256;
            try {
                sha256 = renderClipSpeed(path, adjustment, start, end, percent, destination, stop);
            } catch (const std::exception& error) {
                if (!stop.stop_requested())
                    qWarning("clip speed preview failed: %s", error.what());
            }
            QMetaObject::invokeMethod(
                this,
                [this, generation, destination, sha256] {
                    if (generation_ != generation)
                        return;
                    busy_ = false;
                    if (sha256.isEmpty()) {
                        error_ = tr("Could not prepare the clip speed preview.");
                        emit stateChanged();
                        return;
                    }
                    candidate_ = destination;
                    sha256_ = QString::fromLatin1(sha256);
                    emit stateChanged();
                    emit auditionReady();
                },
                Qt::QueuedConnection
            );
        }
    );
}

void ClipSpeedController::apply(const QString& title) {
    if (busy_ || candidate_.isEmpty())
        return;
    if (worker_.joinable())
        worker_.join();
    busy_ = applying_ = true;
    error_.clear();
    emit stateChanged();
    worker_ = std::jthread([this,
                            assembly = assembly_,
                            revision = revision_,
                            clip = clip_,
                            percent = percent_,
                            path = candidate_,
                            sha256 = sha256_,
                            title] {
        const auto saved =
            backend_.adoptClipSpeed(assembly, revision, clip, percent, path, sha256, title);
        QMetaObject::invokeMethod(
            this,
            [this, saved] {
                busy_ = applying_ = false;
                if (saved.contains(QStringLiteral("error"))) {
                    qWarning(
                        "clip speed adoption failed: %s",
                        qPrintable(saved.value(QStringLiteral("error")).toString())
                    );
                    error_ = tr("Could not apply the clip speed. Open the speed editor again.");
                    emit stateChanged();
                    return;
                }
                emit stateChanged();
                emit applied(saved);
            },
            Qt::QueuedConnection
        );
    });
}
