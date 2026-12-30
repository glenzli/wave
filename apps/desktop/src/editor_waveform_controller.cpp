#include "editor_waveform_controller.hpp"

#include <QElapsedTimer>
#include <QFutureWatcher>
#include <QtConcurrent/QtConcurrentRun>
#include <utility>

#include "echo-desktop-bridge/src/lib.rs.h"
#include "rust/cxx.h"

namespace {
qsizetype waveformBytes(const echo::desktop::WaveformArtifactWire& waveform) {
    std::size_t bytes = sizeof(waveform);
    for (const auto& level : waveform.levels)
        bytes += sizeof(level) + (level.mins.capacity() + level.maxs.capacity()) * sizeof(float);
    return static_cast<qsizetype>(bytes);
}
} // namespace

EditorWaveformController::EditorWaveformController(QString catalogPath, QString cacheRoot) :
    catalog_path_(std::move(catalogPath)), cache_root_(std::move(cacheRoot)) {
    pool_.setMaxThreadCount(1);
}

EditorWaveformController::~EditorWaveformController() {
    // The worker must finish before the editor removes its private workspace.
    pool_.waitForDone();
}

void EditorWaveformController::setSource(QString assetId, QString key) {
    if (key == requested_key_)
        return;
    requested_id_ = std::move(assetId);
    requested_key_ = std::move(key);
    // A failed load should settle for this selection but be retried on return.
    if (!ready_key_.isEmpty() && !waveform_)
        showWaveform({}, {}, false);
    if (const auto* cached = recent_.object(requested_key_))
        showWaveform(requested_key_, *cached, true);
    requestNext();
}

void EditorWaveformController::showWaveform(
    const QString& key,
    SourceWaveformData waveform,
    bool detailReady
) {
    ready_key_ = key;
    waveform_ = std::move(waveform);
    detail_ready_ = detailReady;
    emit waveformChanged();
}

QVariantList EditorWaveformController::inspectWaveform() const {
    QVariantList levels;
    if (!waveform_)
        return levels;
    for (const auto& level : waveform_->levels) {
        const auto buckets = level.mins.size();
        if (buckets == 0)
            continue;
        QVariantList samples;
        for (const auto index : {std::size_t{0}, buckets / 3, buckets / 2, buckets - 1})
            samples.append(
                QVariant(QVariantList{double(level.mins[index]), double(level.maxs[index])})
            );
        levels.append(
            QVariantMap{
                {QStringLiteral("samplesPerBucket"), int(level.samples_per_bucket)},
                {QStringLiteral("buckets"), static_cast<qsizetype>(buckets)},
                {QStringLiteral("samples"), samples},
            }
        );
    }
    return levels;
}

void EditorWaveformController::requestNext() {
    if (loading_ || requested_key_.isEmpty() || (requested_key_ == ready_key_ && detail_ready_))
        return;

    const auto key = requested_key_;
    loading_ = true;
    auto* watcher = new QFutureWatcher<SourceWaveformData>(this);
    connect(watcher, &QFutureWatcher<SourceWaveformData>::finished, this, [this, watcher, key] {
        watcher->deleteLater();
        loading_ = false;
        auto waveform = watcher->result();
        if (waveform)
            recent_.insert(key, new SourceWaveformData(waveform), waveformBytes(*waveform));
        if (key == requested_key_)
            showWaveform(key, std::move(waveform), true);
        // Only the latest selection can start another load or publish a result.
        requestNext();
    });
    watcher->setFuture(
        QtConcurrent::run(
            &pool_,
            [this, catalog = catalog_path_, cache = cache_root_, id = requested_id_, key]()
                -> SourceWaveformData {
                try {
                    QElapsedTimer clock;
                    clock.start();
                    const auto session =
                        echo::desktop::open_session(catalog.toStdString(), cache.toStdString());
                    auto prepared = session->session_prepare_source_waveform(id.toStdString());
                    const auto prepared_us = clock.nsecsElapsed() / 1000;
                    auto overview = echo::desktop::source_waveform_overview(*prepared);
                    if (!overview.levels.empty()) {
                        auto waveform = std::make_shared<const echo::desktop::WaveformArtifactWire>(
                            std::move(overview)
                        );
                        QMetaObject::invokeMethod(
                            this,
                            [this, key, waveform = std::move(waveform)] {
                                if (key == requested_key_ && (key != ready_key_ || !detail_ready_))
                                    showWaveform(key, waveform, false);
                            },
                            Qt::QueuedConnection
                        );
                    }
                    const auto overview_us = clock.nsecsElapsed() / 1000;
                    auto artifact = session->session_complete_source_waveform(std::move(prepared));
                    const auto completed_us = clock.nsecsElapsed() / 1000;
                    SourceWaveformData detail;
                    if (!artifact.levels.empty())
                        detail = std::make_shared<const echo::desktop::WaveformArtifactWire>(
                            std::move(artifact)
                        );
                    if (qEnvironmentVariableIsSet("WAVE_DEBUG_WAVEFORM_TIMINGS"))
                        qInfo(
                            "WAVE_WAVEFORM phases %s %lld %lld %lld %lld",
                            qPrintable(id),
                            prepared_us,
                            overview_us,
                            completed_us,
                            clock.nsecsElapsed() / 1000
                        );
                    return detail;
                } catch (const rust::Error& error) {
                    qWarning("cannot load waveform for %s: %s", qPrintable(id), error.what());
                    return {};
                }
            }
        )
    );
}
