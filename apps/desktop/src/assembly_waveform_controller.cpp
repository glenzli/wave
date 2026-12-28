#include "assembly_waveform_controller.hpp"

#include <QFutureWatcher>
#include <QJsonArray>
#include <QJsonObject>
#include <QQmlEngine>
#include <QtConcurrent/QtConcurrentRun>

#include <algorithm>
#include <utility>

#include "echo-desktop-bridge/src/lib.rs.h"
#include "rust/cxx.h"

namespace {
QJsonArray sourceWaveform(const QString& catalog, const QString& cache, const QString& id) {
    try {
        // A worker-owned session keeps QObject and catalog projection work off
        // the GUI thread. This does not start inference or scanning workers.
        const auto session =
            echo::desktop::open_session(catalog.toStdString(), cache.toStdString());
        const auto artifact = session->session_waveform_artifact(id.toStdString());
        if (artifact.levels.empty())
            return {};
        const auto& level = artifact.levels[0];
        const std::size_t stride = std::max<std::size_t>(1, (level.mins.size() + 8191) / 8192);
        QJsonArray mins, maxs;
        for (std::size_t start = 0; start < level.mins.size(); start += stride) {
            float minimum = 0, maximum = 0;
            for (std::size_t i = start; i < std::min(start + stride, level.mins.size()); ++i) {
                minimum = std::min(minimum, level.mins[i]);
                maximum = std::max(maximum, level.maxs[i]);
            }
            mins.append(minimum);
            maxs.append(maximum);
        }
        if (mins.isEmpty())
            return {};
        // Keep a bounded presentation pyramid so a narrow clip does not trace
        // every overview bucket on the GUI thread. Pairwise extrema preserve
        // transients, including an unpaired final bucket.
        QJsonArray levels;
        auto samplesPerBucket = static_cast<qulonglong>(level.samples_per_bucket) * stride;
        while (true) {
            levels.append(
                QJsonObject{
                    {QStringLiteral("mins"), mins},
                    {QStringLiteral("maxs"), maxs},
                    {QStringLiteral("samplesPerBucket"), static_cast<qint64>(samplesPerBucket)}
                }
            );
            if (mins.size() <= 32)
                break;
            QJsonArray nextMins, nextMaxs;
            for (qsizetype i = 0; i < mins.size(); i += 2) {
                const auto other = std::min(i + 1, mins.size() - 1);
                nextMins.append(std::min(mins[i].toDouble(), mins[other].toDouble()));
                nextMaxs.append(std::max(maxs[i].toDouble(), maxs[other].toDouble()));
            }
            mins = std::move(nextMins);
            maxs = std::move(nextMaxs);
            samplesPerBucket *= 2;
        }
        return levels;
    } catch (const rust::Error&) {
        return {};
    }
}
} // namespace

AssemblyWaveformController::AssemblyWaveformController(
    QString catalogPath,
    QString cacheRoot,
    QObject* parent
) : QObject(parent), catalog_path_(std::move(catalogPath)), cache_root_(std::move(cacheRoot)) {
    pool_.setMaxThreadCount(1);
}

AssemblyWaveformController::~AssemblyWaveformController() {
    pool_.clear();
    pool_.waitForDone();
}

void AssemblyWaveformController::setSources(const QStringList& assetIds) {
    QSet<QString> wanted;
    for (const auto& id : assetIds.mid(0, 256))
        if (!id.isEmpty())
            wanted.insert(id);
    if (wanted == wanted_)
        return;
    const auto removed_sources = wanted_ - wanted;
    wanted_ = std::move(wanted);
    bool removed = false;
    for (const auto& id : removed_sources) {
        if (source_waveforms_.value(id).isValid()) {
            source_waveforms_.clear(id);
            removed = true;
        }
    }
    for (const auto& id : wanted_) {
        // Predeclare the QML binding. An invalid value is still awaiting its
        // artifact; an empty list is a completed lookup with no waveform.
        if (!source_waveforms_.contains(id))
            source_waveforms_.insert(id, QVariant{});
    }
    if (removed)
        emit waveformsChanged();
    requestNext();
}

void AssemblyWaveformController::requestNext() {
    if (loading_ || !qmlEngine(this))
        return;
    for (const auto& id : wanted_) {
        if (source_waveforms_.value(id).isValid())
            continue;
        loading_ = true;
        auto* watcher = new QFutureWatcher<QJsonArray>(this);
        connect(watcher, &QFutureWatcher<QJsonArray>::finished, this, [this, watcher, id] {
            watcher->deleteLater();
            loading_ = false;
            if (auto* engine = qmlEngine(this); engine && wanted_.contains(id)) {
                // Clip delegates and the inspector share one read-only JS pyramid per source.
                const auto levels = engine->toScriptValue(watcher->result());
                source_waveforms_.insert(id, QVariant::fromValue(levels));
                emit waveformsChanged();
            }
            requestNext();
        });
        watcher->setFuture(
            QtConcurrent::run(&pool_, [catalog = catalog_path_, cache = cache_root_, id] {
                return sourceWaveform(catalog, cache, id);
            })
        );
        break;
    }
}

QVariantMap AssemblyWaveformController::waveforms() const {
    QVariantMap snapshot;
    for (const auto& id : wanted_) {
        const auto levels = source_waveforms_.value(id);
        if (levels.isValid())
            snapshot.insert(id, levels);
    }
    return snapshot;
}
