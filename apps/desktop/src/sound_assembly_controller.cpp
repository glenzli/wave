#include "sound_assembly_controller.hpp"
#include "assembly_mix_projection.hpp"
#include "assembly_render_space.hpp"
#include "audio_export_options.hpp"

#include "desktop_backend.hpp"
#include "playback_adjustment_projection.hpp"
#include "playback_controller.hpp"
#include "prepared_assembly_source_cache.hpp"
#include "qt_render_byte_sink.hpp"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QMetaObject>
#include <QSaveFile>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <exception>
#include <functional>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "echo/audio/offline_assembly_wav_renderer.hpp"
#include "echo/audio/offline_wav_renderer.hpp"

namespace {

struct PreparedSourceJob {
    QString source_path;
    QString prepared_path;
    echo::audio::PlaybackAdjustment adjustment;
    QVariantMap identity;
    std::uint64_t required_end_millis = 0;
    std::shared_ptr<echo::audio::PreparedPcmSource> preparing_source = {};
};

struct AssemblyJob {
    QString assembly_id;
    qint64 revision_id = 0;
    std::vector<PreparedSourceJob> sources;
    echo::audio::AssemblyMixPlan plan;
};

void attach_preparing_sources(AssemblyJob& job, std::uint64_t first_play_millis) {
    QHash<QString, std::shared_ptr<echo::audio::PreparedPcmSource>> sources;
    for (auto& source : job.sources) {
        source.preparing_source =
            std::make_shared<echo::audio::PreparedPcmSource>(source.prepared_path.toStdString());
        sources.insert(source.prepared_path, source.preparing_source);
    }
    const auto context =
        first_play_millis
        - std::min(first_play_millis, std::uint64_t{echo::audio::kMaximumAssemblyWarmupMillis});
    // Put the clips needed at the initial position and for immediate playback
    // ahead of material used only later in the timeline.
    constexpr std::uint64_t initial_lookahead_millis = 250;
    QSet<QString> first_sources;
    for (auto& track : job.plan.tracks)
        for (auto& clip : track.clips) {
            const auto path = QString::fromStdString(clip.path);
            clip.preparing_source = sources.value(path);
            const auto end =
                clip.timeline_start_millis + clip.source_end_millis - clip.source_start_millis;
            if (end > context
                && clip.timeline_start_millis < first_play_millis + initial_lookahead_millis)
                first_sources.insert(path);
        }
    std::stable_partition(job.sources.begin(), job.sources.end(), [&](const auto& source) {
        return first_sources.contains(source.prepared_path);
    });
}

void discard_source_preparation(const AssemblyJob& job, const QString& preparation_root) {
    if (!job.sources.empty() && job.sources.front().preparing_source) {
        for (const auto& source : job.sources)
            source.preparing_source->fail();
    } else {
        QDir(preparation_root).removeRecursively();
    }
}

int prepare_assembly_sources(
    AssemblyJob& job,
    const PreparedAssemblySourceCache& cache,
    AssemblyRenderSpace& space,
    std::stop_token stop,
    const std::function<void(double)>& progress
) {
    constexpr std::size_t max_workers = 3;
    const auto count = job.sources.size();
    if (count == 0)
        return 0;

    std::vector<PreparedAssemblySourceCache::Result> results(count);
    std::vector<double> source_progress(count);
    std::atomic_size_t next_source = 0;
    std::stop_source preparation_stop;
    const std::stop_callback propagate_stop(stop, [&] { preparation_stop.request_stop(); });
    const auto cancelled = [&] { return preparation_stop.stop_requested(); };
    std::mutex status_mutex;
    std::exception_ptr failure;
    double progress_sum = 0;
    auto last_report = std::chrono::steady_clock::now() - std::chrono::milliseconds(80);
    const auto report_source_progress = [&](std::size_t index, double value) {
        std::lock_guard lock(status_mutex);
        progress_sum += value - source_progress[index];
        source_progress[index] = value;
        const auto now = std::chrono::steady_clock::now();
        if (now - last_report >= std::chrono::milliseconds(80)) {
            last_report = now;
            progress(std::clamp(progress_sum / static_cast<double>(count), 0.0, 1.0));
        }
    };

    const auto prepare = [&] {
        try {
            while (!cancelled()) {
                const auto index = next_source.fetch_add(1, std::memory_order_relaxed);
                if (index >= count)
                    return;
                const auto& source = job.sources[index];
                results[index] = cache.prepare(
                    source.source_path,
                    source.identity,
                    source.adjustment,
                    {
                        .cancelled = cancelled,
                        .progress = [&,
                                     index](double value) { report_source_progress(index, value); },
                        .reserve_output =
                            [&space, &source](std::uint64_t bytes) {
                                space.reserve(
                                    QFileInfo(source.prepared_path).absolutePath(),
                                    bytes
                                );
                            },
                    },
                    source.required_end_millis * 48,
                    source.preparing_source.get()
                );
                report_source_progress(index, 1.0);
            }
        } catch (...) {
            std::lock_guard lock(status_mutex);
            if (!failure)
                failure = std::current_exception();
            preparation_stop.request_stop();
        }
    };

    std::vector<std::jthread> workers;
    try {
        for (std::size_t worker = 1; worker < std::min(max_workers, count); ++worker)
            workers.emplace_back(prepare);
    } catch (...) {
        preparation_stop.request_stop();
        throw;
    }
    prepare();
    for (auto& worker : workers)
        worker.join();
    if (failure)
        std::rethrow_exception(failure);
    if (cancelled())
        throw echo::audio::OfflineRenderCancelled();
    progress(1.0);

    QHash<QString, QString> prepared_paths;
    int reused_sources = 0;
    for (std::size_t index = 0; index < count; ++index) {
        prepared_paths.insert(job.sources[index].prepared_path, results[index].path);
        if (results[index].reused)
            ++reused_sources;
    }
    for (auto& track : job.plan.tracks) {
        for (auto& clip : track.clips) {
            const auto path = prepared_paths.constFind(QString::fromStdString(clip.path));
            if (path != prepared_paths.cend() && *path != QString::fromStdString(clip.path)) {
                clip.path = path->toStdString();
                clip.preparing_source.reset();
            }
        }
    }
    return reused_sources;
}

// A stopped audition can change a clip gain while retaining its prepared PCM.
QVariantMap mix_topology(const QVariantMap& revision, bool update_playback) {
    QVariantList tracks;
    for (const auto& item : revision.value(QStringLiteral("tracks")).toList()) {
        auto track = item.toMap();
        for (const auto* key :
             {"gainCentibels", "panPercent", "muted", "solo", "name", "volumeAutomation"})
            track.remove(QLatin1String(key));
        if (!update_playback) {
            const auto key = QStringLiteral("clips");
            auto clips = track.value(key).toList();
            for (auto& item : clips) {
                auto clip = item.toMap();
                clip.remove(QStringLiteral("gainCentibels"));
                item = std::move(clip);
            }
            track.insert(key, std::move(clips));
        }
        QVariantList send_targets;
        for (const auto& send : track.take(QStringLiteral("sends")).toList())
            send_targets.push_back(send.toMap().value(QStringLiteral("busId")));
        track.insert(QStringLiteral("sendTargets"), send_targets);
        tracks.push_back(track);
    }
    QVariantList buses;
    for (const auto& item : revision.value(QStringLiteral("buses")).toList()) {
        auto bus = item.toMap();
        for (const auto* key : {"gainCentibels", "panPercent", "muted", "name", "volumeAutomation"})
            bus.remove(QLatin1String(key));
        buses.push_back(bus);
    }
    auto master = revision.value(QStringLiteral("master")).toMap();
    master.remove(QStringLiteral("gainCentibels"));
    return {
        {QStringLiteral("id"), revision.value(QStringLiteral("id"))},
        {QStringLiteral("assemblyId"), revision.value(QStringLiteral("assemblyId"))},
        {QStringLiteral("tracks"), tracks},
        {QStringLiteral("buses"), buses},
        {QStringLiteral("master"), master},
        {QStringLiteral("sources"), revision.value(QStringLiteral("clipSources"))}
    };
}

bool mix_integer(const QVariant& value, int low, int high, std::int16_t& result) {
    bool ok = false;
    const double number = value.toDouble(&ok);
    if (!ok || !std::isfinite(number) || number < low || number > high
        || std::trunc(number) != number)
        return false;
    result = static_cast<std::int16_t>(number);
    return true;
}

bool same_file(const QString& source, const QString& destination) {
    const QFileInfo source_info(source);
    const QFileInfo destination_info(destination);
    const QString source_canonical = source_info.canonicalFilePath();
    const QString destination_canonical = destination_info.canonicalFilePath();
    if (!source_canonical.isEmpty() && !destination_canonical.isEmpty()) {
        return source_canonical == destination_canonical;
    }
    return source_info.absoluteFilePath() == destination_info.absoluteFilePath();
}

std::optional<echo::audio::AssemblyFadeCurve> assembly_fade_curve(const QVariant& value) {
    const QString stored = value.toString();
    if (stored == QStringLiteral("linear")) {
        return echo::audio::AssemblyFadeCurve::Linear;
    }
    if (stored == QStringLiteral("smooth")) {
        return echo::audio::AssemblyFadeCurve::Smooth;
    }
    if (stored == QStringLiteral("equal_power")) {
        return echo::audio::AssemblyFadeCurve::EqualPower;
    }
    bool numeric = false;
    const int legacy_value = value.toInt(&numeric);
    if (numeric && legacy_value >= 0 && legacy_value <= 2) {
        return static_cast<echo::audio::AssemblyFadeCurve>(legacy_value);
    }
    return std::nullopt;
}

std::optional<AssemblyJob>
assembly_job(const QVariantMap& revision, const QString& preparation_root, QString& error) {
    AssemblyJob job;
    job.assembly_id = revision.value(QStringLiteral("assemblyId")).toString();
    job.revision_id = revision.value(QStringLiteral("revisionId")).toLongLong();
    if (job.assembly_id.isEmpty() || job.revision_id <= 0) {
        error = QStringLiteral("assembly revision identity is invalid");
        return std::nullopt;
    }
    const QVariantList source_values = revision.value(QStringLiteral("clipSources")).toList();
    QHash<QString, QVariantMap> source_by_clip;
    for (const QVariant& item : source_values) {
        const QVariantMap source = item.toMap();
        source_by_clip.insert(source.value(QStringLiteral("clipId")).toString(), source);
    }

    QHash<QString, QString> prepared_by_key;
    const QVariantList track_values = revision.value(QStringLiteral("tracks")).toList();
    for (const QVariant& track_item : track_values) {
        const QVariantMap track_value = track_item.toMap();
        echo::audio::AssemblyTrackMix track;
        track.gain_centibels =
            static_cast<std::int16_t>(track_value.value(QStringLiteral("gainCentibels")).toInt());
        track.pan_percent =
            static_cast<std::int16_t>(track_value.value(QStringLiteral("panPercent")).toInt());
        track.muted = track_value.value(QStringLiteral("muted")).toBool();
        track.solo = track_value.value(QStringLiteral("solo")).toBool();
        for (const QVariant& clip_item : track_value.value(QStringLiteral("clips")).toList()) {
            const QVariantMap clip_value = clip_item.toMap();
            const QString clip_id = clip_value.value(QStringLiteral("id")).toString();
            if (!source_by_clip.contains(clip_id)) {
                error = QStringLiteral("assembly clip source cannot be resolved");
                return std::nullopt;
            }
            const QVariantMap source = source_by_clip.value(clip_id);
            const QString source_path = source.value(QStringLiteral("path")).toString();
            const qint64 adjustment_revision =
                source.value(QStringLiteral("adjustmentRevisionId")).toLongLong();
            const QString source_key =
                source_path + QChar(0x1f) + QString::number(adjustment_revision);
            QString prepared_path = prepared_by_key.value(source_key);
            if (prepared_path.isEmpty()) {
                const auto adjustment = PlaybackAdjustmentProjection::fromAssetMap(source);
                if (!adjustment.has_value()) {
                    error = QStringLiteral("assembly source adjustment is invalid");
                    return std::nullopt;
                }
                prepared_path =
                    QDir(preparation_root)
                        .filePath(QStringLiteral("source-%1.wav").arg(job.sources.size()));
                prepared_by_key.insert(source_key, prepared_path);
                job.sources.push_back({source_path, prepared_path, *adjustment, source});
            }
            echo::audio::AssemblyClipSource clip;
            clip.path = prepared_path.toStdString();
            clip.source_start_millis = static_cast<std::uint64_t>(
                clip_value.value(QStringLiteral("sourceStartMillis")).toULongLong()
            );
            clip.source_end_millis = static_cast<std::uint64_t>(
                clip_value.value(QStringLiteral("sourceEndMillis")).toULongLong()
            );
            clip.timeline_start_millis = static_cast<std::uint64_t>(
                clip_value.value(QStringLiteral("timelineStartMillis")).toULongLong()
            );
            clip.gain_centibels = static_cast<std::int16_t>(
                clip_value.value(QStringLiteral("gainCentibels")).toInt()
            );
            clip.pan_percent =
                static_cast<std::int16_t>(clip_value.value(QStringLiteral("panPercent")).toInt());
            clip.fade_in_millis = static_cast<std::uint64_t>(
                clip_value.value(QStringLiteral("fadeInMillis")).toULongLong()
            );
            clip.fade_out_millis = static_cast<std::uint64_t>(
                clip_value.value(QStringLiteral("fadeOutMillis")).toULongLong()
            );
            const auto fade_in_curve =
                assembly_fade_curve(clip_value.value(QStringLiteral("fadeInCurve")));
            const auto fade_out_curve =
                assembly_fade_curve(clip_value.value(QStringLiteral("fadeOutCurve")));
            if (!fade_in_curve.has_value() || !fade_out_curve.has_value()) {
                error = QStringLiteral("assembly clip fade curve is invalid");
                return std::nullopt;
            }
            clip.fade_in_curve = *fade_in_curve;
            clip.fade_out_curve = *fade_out_curve;
            clip.muted = clip_value.value(QStringLiteral("muted")).toBool();
            const auto envelope = clip_value.value(QStringLiteral("gainEnvelope")).toMap();
            clip.gain_envelope_enabled = envelope.value(QStringLiteral("enabled")).toBool();
            for (const auto& value : envelope.value(QStringLiteral("points")).toList()) {
                const auto point = value.toMap();
                clip.gain_envelope.push_back(
                    {point.value(QStringLiteral("sourceMillis")).toULongLong(),
                     static_cast<std::int16_t>(
                         point.value(QStringLiteral("gainCentibels")).toInt()
                     )}
                );
            }
            track.clips.push_back(std::move(clip));
        }
        job.plan.tracks.push_back(std::move(track));
    }
    if (!projectAssemblyRouting(revision, job.plan)) {
        error = SoundAssemblyController::tr("The mixer routing or insert settings are invalid.");
        return std::nullopt;
    }
    const QVariantMap master = revision.value(QStringLiteral("master")).toMap();
    job.plan.master_gain_centibels =
        static_cast<std::int16_t>(master.value(QStringLiteral("gainCentibels")).toInt());
    job.plan.limiter_enabled = master.value(QStringLiteral("limiterEnabled"), true).toBool();
    job.plan.limiter_ceiling_centibels = static_cast<std::int16_t>(
        master.value(QStringLiteral("limiterCeilingCentibels"), -100).toInt()
    );
    job.plan.limiter_release_millis = static_cast<std::uint16_t>(
        master.value(QStringLiteral("limiterReleaseMillis"), 100).toInt()
    );
    if (job.sources.empty() || job.plan.tracks.empty()) {
        error = QStringLiteral("assembly has no renderable clips");
        return std::nullopt;
    }
    return job;
}

} // namespace

SoundAssemblyController::SoundAssemblyController(
    DesktopBackend& backend,
    PlaybackController& player,
    QObject* parent
) :
    QObject(parent), backend_(backend), player_(player),
    preview_directory_(QDir::temp().filePath(QStringLiteral("echo-assembly-XXXXXX"))) {
    preview_directory_.setAutoRemove(true);
}

SoundAssemblyController::~SoundAssemblyController() {
    player_.stop();
    stopWorker();
}

void SoundAssemblyController::preparePreview(const QVariantMap& revision) {
    prepareRangePreview(revision, 0, 0);
}

void SoundAssemblyController::prepareRangePreview(
    const QVariantMap& revision,
    qint64 startMillis,
    qint64 endMillis,
    qint64 firstPlayMillis
) {
    if (startMillis < 0 || endMillis < 0 || (endMillis > 0 && endMillis <= startMillis)
        || (firstPlayMillis >= 0
            && (firstPlayMillis < startMillis
                || (endMillis > 0 && firstPlayMillis >= endMillis)))) {
        reject(tr("The preview range is invalid."));
        return;
    }
    if (!preview_directory_.isValid()) {
        reject(tr("Cannot create the private assembly preview directory."));
        return;
    }
    start(
        revision,
        preview_directory_.path(),
        true,
        false,
        startMillis,
        endMillis,
        std::nullopt,
        firstPlayMillis
    );
}

void SoundAssemblyController::exportAssembly(
    const QVariantMap& revision,
    const QUrl& destination,
    qint64 startMillis,
    qint64 endMillis
) {
    if (!destination.isLocalFile()) {
        reject(tr("The assembly destination must be a local file."));
        return;
    }
    if (startMillis < 0 || endMillis < 0
        || (endMillis == 0 ? startMillis != 0 : endMillis <= startMillis)) {
        reject(tr("The mixdown range is invalid."));
        return;
    }
    try {
        start(
            revision,
            AudioExportOptions::destination(
                destination,
                AudioExportOptions::profile(export_options_)
            ),
            false,
            false,
            startMillis,
            endMillis
        );
    } catch (const std::exception& error) {
        reject(QString::fromUtf8(error.what()));
    }
}

void SoundAssemblyController::saveToMemory(const QVariantMap& revision) {
    const auto destination =
        backend_.memoryOutputDestination(revision.value(QStringLiteral("id")).toString());
    if (destination.contains(QStringLiteral("error"))) {
        reject(destination.value(QStringLiteral("error")).toString());
        return;
    }
    start(revision, destination.value(QStringLiteral("path")).toString(), false, true);
}

void SoundAssemblyController::exportStems(
    const QVariantMap& revision,
    const QUrl& directory,
    bool mixOutputs,
    qint64 startMillis,
    qint64 endMillis
) {
    exportFolder(
        revision,
        directory,
        mixOutputs ? AssemblyStemMode::MixOutputs : AssemblyStemMode::Tracks,
        startMillis,
        endMillis
    );
}

void SoundAssemblyController::exportDeliveryPackage(
    const QVariantMap& revision,
    const QUrl& directory,
    qint64 startMillis,
    qint64 endMillis
) {
    exportFolder(revision, directory, AssemblyStemMode::DeliveryPackage, startMillis, endMillis);
}

void SoundAssemblyController::exportFolder(
    const QVariantMap& revision,
    const QUrl& directory,
    AssemblyStemMode mode,
    qint64 startMillis,
    qint64 endMillis
) {
    const QFileInfo folder(directory.toLocalFile());
    if (!directory.isLocalFile() || !folder.isDir()) {
        reject(tr("Choose a local output folder."));
        return;
    }
    if (startMillis < 0 || endMillis < 0
        || (endMillis == 0 ? startMillis != 0 : endMillis <= startMillis)) {
        reject(tr("The mixdown range is invalid."));
        return;
    }
    start(revision, folder.canonicalFilePath(), false, false, startMillis, endMillis, mode);
}

void SoundAssemblyController::start(
    const QVariantMap& revision,
    const QString& destination,
    bool preview,
    bool preserveMemory,
    qint64 startMillis,
    qint64 endMillis,
    std::optional<AssemblyStemMode> stems,
    qint64 firstPlayMillis
) {
    echo::audio::AudioExportProfile profile;
    try {
        profile = AudioExportOptions::profile(
            preview || preserveMemory ? QVariantMap{} : export_options_
        );
        if (!preview && !preserveMemory
            && export_options_.value(QStringLiteral("includeMemoryInfo")).toBool())
            AudioExportOptions::attachMemory(
                profile,
                backend_.exportMemoryInfo(revision.value(QStringLiteral("id")).toString(), true)
            );
    } catch (const std::exception& error) {
        reject(QString::fromUtf8(error.what()));
        return;
    }
    if (destination.isEmpty()) {
        reject(tr("The assembly destination is invalid."));
        return;
    }
    const QVariantList source_values = revision.value(QStringLiteral("clipSources")).toList();
    for (const QVariant& item : source_values) {
        if (same_file(item.toMap().value(QStringLiteral("path")).toString(), destination)) {
            reject(tr("The mixdown cannot replace an immutable Original."));
            return;
        }
    }
    stopWorker();
    if (preview) {
        preview_plan_.reset();
        preview_revision_.clear();
        player_.stop();
    }
    const std::uint64_t generation = generation_.fetch_add(1) + 1;
    const QString preparation_root =
        QDir(preview_directory_.path()).filePath(QStringLiteral("job-%1").arg(generation));
    if (!QDir().mkpath(preparation_root)) {
        reject(tr("Cannot create the private assembly preparation directory."));
        return;
    }
    QString projection_error;
    auto projected = assembly_job(revision, preparation_root, projection_error);
    if (!projected.has_value()) {
        QDir(preparation_root).removeRecursively();
        reject(projection_error);
        return;
    }

    projected->plan.render_start_millis = static_cast<std::uint64_t>(startMillis);
    projected->plan.render_end_millis = static_cast<std::uint64_t>(endMillis);
    if (endMillis > 0) {
        const auto clip_end = [](const auto& clip) {
            return clip.timeline_start_millis + clip.source_end_millis - clip.source_start_millis;
        };
        const auto end = projected->plan.render_end_millis;
        const bool in_bounds = std::ranges::any_of(projected->plan.tracks, [&](const auto& track) {
            return std::ranges::any_of(track.clips, [&](const auto& clip) {
                return clip_end(clip) >= end;
            });
        });
        if (!in_bounds) {
            QDir(preparation_root).removeRecursively();
            reject(tr("The selected range extends beyond the mix."));
            return;
        }
        // The mixer also reads sources before the requested window to warm up inserts.
        const auto start = projected->plan.render_start_millis;
        const auto warmup_start =
            start - std::min(start, std::uint64_t{echo::audio::kMaximumAssemblyWarmupMillis});
        QHash<QString, std::uint64_t> source_ends;
        for (const auto& track : projected->plan.tracks) {
            for (const auto& clip : track.clips) {
                const auto end_of_clip = clip_end(clip);
                if (clip.timeline_start_millis >= end || end_of_clip <= warmup_start)
                    continue;
                auto& source_end = source_ends[QString::fromStdString(clip.path)];
                source_end = std::max(
                    source_end,
                    clip.source_start_millis + std::min(end, end_of_clip)
                        - clip.timeline_start_millis
                );
            }
        }
        for (auto& source : projected->sources)
            source.required_end_millis = source_ends.value(source.prepared_path);
        std::erase_if(projected->sources, [](const PreparedSourceJob& source) {
            return source.required_end_millis == 0;
        });
    }
    std::optional<echo::audio::AssemblyMixPlan> early_plan;
    if (firstPlayMillis >= 0) {
        attach_preparing_sources(*projected, static_cast<std::uint64_t>(firstPlayMillis));
        early_plan = projected->plan;
    }
    running_ = true;
    has_result_ = false;
    reused_source_count_ = 0;
    stem_count_ = 0;
    progress_ = 0.0;
    error_text_.clear();
    emit stateChanged();
    emit progressChanged();
    QSet<QString> pinned_sources;
    if (preview_plan_)
        for (const auto& track : preview_plan_->tracks)
            for (const auto& clip : track.clips)
                pinned_sources.insert(QString::fromStdString(clip.path));
    worker_ = std::jthread([this,
                            revision,
                            generation,
                            destination,
                            preview,
                            preserveMemory,
                            stems,
                            profile,
                            preparation_root,
                            preparing_playback = early_plan.has_value(),
                            pinned_sources,
                            job = std::move(*projected)](std::stop_token stop_token) mutable {
        PreparedAssemblySourceCache source_cache(
            QDir(preview_directory_.path()).filePath(QStringLiteral("sources"))
        );
        bool preparing_sources = false;
        try {
            AssemblyRenderSpace space;
            if (!preview && !stems) {
                if (const auto error = backend_.validateExportDestination(destination);
                    !error.isEmpty()) {
                    throw std::runtime_error(error.toStdString());
                }
                space.reserveDelivery(QFileInfo(destination).absolutePath(), job.plan, profile);
            }
            const double preparation_share = preview ? 1.0 : stems ? 0.25 : 0.6;
            preparing_sources = true;
            const int reused_sources = prepare_assembly_sources(
                job,
                source_cache,
                space,
                stop_token,
                [this, generation, preparation_share](double value) {
                    QMetaObject::invokeMethod(
                        this,
                        [this, generation, overall = preparation_share * value] {
                            if (generation_.load() == generation) {
                                progress_ = overall;
                                emit progressChanged();
                            }
                        },
                        Qt::QueuedConnection
                    );
                }
            );
            preparing_sources = false;

            if (preview) {
                if (stop_token.stop_requested())
                    throw echo::audio::OfflineRenderCancelled();
                for (const auto& track : job.plan.tracks)
                    for (const auto& clip : track.clips)
                        pinned_sources.insert(QString::fromStdString(clip.path));
                source_cache.trim(4ULL * 1024ULL * 1024ULL * 1024ULL, pinned_sources);
                if (!preparing_playback)
                    QDir(preparation_root).removeRecursively();
                QMetaObject::invokeMethod(
                    this,
                    [this,
                     generation,
                     revision,
                     plan = std::move(job.plan),
                     reused_sources]() mutable {
                        if (generation_.load() != generation)
                            return;
                        preview_plan_ = std::move(plan);
                        preview_revision_ = revision;
                        preparing_playback_ = false;
                        running_ = false;
                        reused_source_count_ = reused_sources;
                        progress_ = 1.0;
                        // The UI owns admission to playback and its initial seek.
                        emit progressChanged();
                        emit stateChanged();
                    },
                    Qt::QueuedConnection
                );
                return;
            }

            const auto source_disclosure =
                backend_.exportSourceDisclosure(job.assembly_id, job.revision_id);
            auto last_progress = std::chrono::steady_clock::now() - std::chrono::seconds(1);
            const echo::audio::OfflineRenderCallbacks render_callbacks{
                .cancelled = [&stop_token] { return stop_token.stop_requested(); },
                .progress =
                    [this, generation, preparation_share, &last_progress](double value) {
                        const auto now = std::chrono::steady_clock::now();
                        if (value < 1.0 && now - last_progress < std::chrono::milliseconds(80))
                            return;
                        last_progress = now;
                        const double overall =
                            preparation_share + (1.0 - preparation_share) * value;
                        QMetaObject::invokeMethod(
                            this,
                            [this, generation, overall] {
                                if (generation_.load() == generation) {
                                    progress_ = overall;
                                    emit progressChanged();
                                }
                            },
                            Qt::QueuedConnection
                        );
                    }
            };
            if (stems) {
                const auto delivery = exportAssemblyStems(
                    job.plan,
                    revision,
                    destination,
                    *stems,
                    profile,
                    space,
                    render_callbacks,
                    source_disclosure
                );
                QDir(preparation_root).removeRecursively();
                source_cache.trim(4ULL * 1024ULL * 1024ULL * 1024ULL, pinned_sources);
                QMetaObject::invokeMethod(
                    this,
                    [this, generation, delivery, reused_sources] {
                        if (generation_.load() != generation)
                            return;
                        running_ = false;
                        reused_source_count_ = reused_sources;
                        has_result_ = true;
                        output_path_ = delivery.directory;
                        stem_count_ = delivery.count;
                        progress_ = 1.0;
                        emit progressChanged();
                        emit stateChanged();
                    },
                    Qt::QueuedConnection
                );
                return;
            }
            QSaveFile output(destination);
            output.setDirectWriteFallback(false);
            if (!output.open(QIODevice::WriteOnly)) {
                throw std::runtime_error(output.errorString().toStdString());
            }
            QtRenderByteSink sink(output);
            const auto result = echo::audio::AudioExporter::render_assembly(
                job.plan,
                sink,
                profile,
                render_callbacks,
                source_disclosure.toStdString()
            );
            if (stop_token.stop_requested()) {
                throw echo::audio::OfflineRenderCancelled();
            }
            if (!preview) {
                if (const auto error = backend_.validateExportDestination(destination);
                    !error.isEmpty()) {
                    throw std::runtime_error(error.toStdString());
                }
            }
            if (!output.commit()) {
                throw std::runtime_error(output.errorString().toStdString());
            }
            QDir(preparation_root).removeRecursively();
            source_cache.trim(4ULL * 1024ULL * 1024ULL * 1024ULL, pinned_sources);
            QString publication_error;
            if (!preview) {
                publication_error = backend_.recordSoundAssemblyExport(
                    job.assembly_id,
                    job.revision_id,
                    destination,
                    result.sample_rate,
                    result.channel_count,
                    result.bit_depth,
                    result.frame_count,
                    result.size_bytes,
                    result.integrated_lufs,
                    result.true_peak_dbtp,
                    preserveMemory,
                    source_disclosure,
                    QString::fromStdString(profile.format)
                );
            }
            QMetaObject::invokeMethod(
                this,
                [this,
                 generation,
                 destination,
                 preview,
                 preserveMemory,
                 assemblyId = job.assembly_id,
                 result,
                 reused_sources,
                 publication_error] {
                    if (generation_.load() != generation) {
                        return;
                    }
                    running_ = false;
                    reused_source_count_ = reused_sources;
                    has_result_ = !preview && publication_error.isEmpty();
                    progress_ = 1.0;
                    integrated_lufs_ = result.integrated_lufs;
                    true_peak_dbtp_ = result.true_peak_dbtp;
                    error_text_ = publication_error;
                    output_path_ = destination;
                    if (preserveMemory && publication_error.isEmpty()) {
                        backend_.refresh();
                        emit memorySaved(assemblyId);
                    }
                    emit progressChanged();
                    emit stateChanged();
                },
                Qt::QueuedConnection
            );
        } catch (const echo::audio::OfflineRenderCancelled&) {
            discard_source_preparation(job, preparation_root);
            QMetaObject::invokeMethod(
                this,
                [this, generation] {
                    if (generation_.load() == generation) {
                        discardPreparingPlayback();
                        running_ = false;
                        progress_ = 0.0;
                        emit progressChanged();
                        emit stateChanged();
                    }
                },
                Qt::QueuedConnection
            );
        } catch (const std::exception& exception) {
            discard_source_preparation(job, preparation_root);
            if (preparing_sources && dynamic_cast<const AssemblySpaceError*>(&exception))
                source_cache.trim(0, pinned_sources);
            const QString message = QString::fromUtf8(exception.what());
            QMetaObject::invokeMethod(
                this,
                [this, generation, message] {
                    if (generation_.load() == generation) {
                        discardPreparingPlayback();
                        running_ = false;
                        error_text_ = message;
                        emit stateChanged();
                    }
                },
                Qt::QueuedConnection
            );
        }
    });
    if (early_plan) {
        preview_plan_ = std::move(early_plan);
        preview_revision_ = revision;
        preparing_playback_ = true;
        emit stateChanged();
    }
}

void SoundAssemblyController::cancel() {
    stopWorker();
    running_ = false;
    progress_ = 0.0;
    emit progressChanged();
    emit stateChanged();
}

bool SoundAssemblyController::running() const {
    return running_;
}
bool SoundAssemblyController::hasPreview() const {
    return preview_plan_.has_value();
}
bool SoundAssemblyController::hasResult() const {
    return has_result_;
}
qreal SoundAssemblyController::progress() const {
    return progress_;
}
bool SoundAssemblyController::playPreview(qint64 startMillis) {
    if ((running_ && !preparing_playback_) || !preview_plan_ || startMillis < 0)
        return false;
    if (!player_.playAssembly(*preview_plan_, startMillis)) {
        error_text_ = player_.errorText();
        emit stateChanged();
        return false;
    }
    return true;
}
bool SoundAssemblyController::updatePreviewMix(const QVariantMap& revision, bool updatePlayback) {
    if (running_ || !preview_plan_
        || mix_topology(revision, updatePlayback)
               != mix_topology(preview_revision_, updatePlayback))
        return false;
    auto controls = echo::audio::assembly_mix_controls(*preview_plan_);
    const auto tracks = revision.value(QStringLiteral("tracks")).toList();
    const auto buses = revision.value(QStringLiteral("buses")).toList();
    const auto previous_tracks = preview_revision_.value(QStringLiteral("tracks")).toList();
    const auto previous_buses = preview_revision_.value(QStringLiteral("buses")).toList();
    if (static_cast<std::size_t>(tracks.size()) != controls.track_count
        || static_cast<std::size_t>(buses.size()) != controls.bus_count)
        return false;
    const auto read_fader = [](const QVariantMap& strip, auto& control) {
        control.muted = strip.value(QStringLiteral("muted")).toBool();
        return mix_integer(
                   strip.value(QStringLiteral("gainCentibels")),
                   -2400,
                   1200,
                   control.gain_centibels
               )
               && mix_integer(
                   strip.value(QStringLiteral("panPercent")),
                   -100,
                   100,
                   control.pan_percent
               );
    };
    using Lane = std::optional<echo::audio::AssemblyVolumeAutomation>;
    std::array<Lane, echo::audio::kMaximumAssemblyTracks> track_lanes;
    std::array<Lane, echo::audio::kMaximumAssemblyBuses> bus_lanes;
    std::array<std::vector<std::int16_t>, echo::audio::kMaximumAssemblyTracks> clip_gains;
    const auto read_lane =
        [updatePlayback](const QVariantMap& strip, const QVariant& previous, Lane& lane) {
            const auto key = QStringLiteral("volumeAutomation");
            const auto value = strip.value(key);
            if (value == previous.toMap().value(key))
                return true;
            // Keyframes are immutable during streaming. A stopped player can
            // adopt a different curve with the same prepared source plan.
            return !updatePlayback
                   && projectAssemblyVolumeAutomation(value.toMap(), lane.emplace());
        };
    for (qsizetype i = 0; i < tracks.size(); ++i) {
        const auto track = tracks[i].toMap();
        const auto index = static_cast<std::size_t>(i);
        auto& control = controls.tracks[index];
        if (!read_fader(track, control)
            || !read_lane(track, previous_tracks[i], track_lanes[index]))
            return false;
        control.solo = track.value(QStringLiteral("solo")).toBool();
        if (!updatePlayback) {
            const auto clips = track.value(QStringLiteral("clips")).toList();
            auto& gains = clip_gains[index];
            if (static_cast<std::size_t>(clips.size()) != preview_plan_->tracks[index].clips.size())
                return false;
            gains.reserve(static_cast<std::size_t>(clips.size()));
            for (const auto& clip : clips) {
                std::int16_t gain = 0;
                if (!mix_integer(
                        clip.toMap().value(QStringLiteral("gainCentibels")),
                        -2400,
                        1200,
                        gain
                    ))
                    return false;
                gains.push_back(gain);
            }
        }
        const auto sends = track.value(QStringLiteral("sends")).toList();
        const auto& routes = preview_plan_->tracks[index].sends;
        if (static_cast<std::size_t>(sends.size()) != routes.size())
            return false;
        for (qsizetype j = 0; j < sends.size(); ++j) {
            const auto bus = routes[static_cast<std::size_t>(j)].bus_index;
            if (!mix_integer(
                    sends[j].toMap().value(QStringLiteral("gainCentibels")),
                    -6000,
                    0,
                    control.send_gain_centibels[bus]
                ))
                return false;
        }
    }
    for (qsizetype i = 0; i < buses.size(); ++i) {
        const auto index = static_cast<std::size_t>(i);
        const auto bus = buses[i].toMap();
        if (!read_fader(bus, controls.buses[index])
            || !read_lane(bus, previous_buses[i], bus_lanes[index]))
            return false;
    }
    if (!mix_integer(
            revision.value(QStringLiteral("master")).toMap().value(QStringLiteral("gainCentibels")),
            -2400,
            1200,
            controls.master_gain_centibels
        ))
        return false;
    if (updatePlayback && !player_.updateAssemblyMix(controls))
        return false;
    for (std::size_t i = 0; i < controls.track_count; ++i) {
        auto& track = preview_plan_->tracks[i];
        const auto& control = controls.tracks[i];
        track.gain_centibels = control.gain_centibels;
        track.pan_percent = control.pan_percent;
        track.muted = control.muted;
        track.solo = control.solo;
        if (track_lanes[i])
            track.volume_automation = std::move(*track_lanes[i]);
        for (std::size_t clip = 0; clip < clip_gains[i].size(); ++clip)
            track.clips[clip].gain_centibels = clip_gains[i][clip];
        for (auto& send : track.sends)
            send.gain_centibels = control.send_gain_centibels[send.bus_index];
    }
    for (std::size_t i = 0; i < controls.bus_count; ++i) {
        auto& bus = preview_plan_->buses[i];
        const auto& control = controls.buses[i];
        bus.gain_centibels = control.gain_centibels;
        bus.pan_percent = control.pan_percent;
        bus.muted = control.muted;
        if (bus_lanes[i])
            bus.volume_automation = std::move(*bus_lanes[i]);
    }
    preview_plan_->master_gain_centibels = controls.master_gain_centibels;
    preview_revision_ = revision;
    return true;
}
QString SoundAssemblyController::outputPath() const {
    return output_path_;
}
qreal SoundAssemblyController::integratedLufs() const {
    return integrated_lufs_;
}
qreal SoundAssemblyController::truePeakDbtp() const {
    return true_peak_dbtp_;
}
QString SoundAssemblyController::errorText() const {
    return error_text_;
}

void SoundAssemblyController::stopWorker() {
    generation_.fetch_add(1);
    if (worker_.joinable()) {
        worker_.request_stop();
        discardPreparingPlayback();
        worker_.join();
    }
}

void SoundAssemblyController::discardPreparingPlayback() {
    if (!preparing_playback_)
        return;
    preparing_playback_ = false;
    preview_plan_.reset();
    preview_revision_.clear();
    player_.stop();
}

void SoundAssemblyController::reject(const QString& message) {
    stopWorker();
    running_ = false;
    has_result_ = false;
    error_text_ = message;
    emit stateChanged();
}
