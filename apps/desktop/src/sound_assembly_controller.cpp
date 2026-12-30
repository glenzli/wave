#include "sound_assembly_controller.hpp"
#include "assembly_audition_loudness.hpp"
#include "assembly_mix_projection.hpp"
#include "assembly_render_activity.hpp"
#include "assembly_render_space.hpp"
#include "audio_export_file.hpp"
#include "audio_export_options.hpp"

#include "desktop_backend.hpp"
#include "playback_adjustment_projection.hpp"
#include "playback_controller.hpp"
#include "prepared_assembly_source_cache.hpp"
#include "qt_render_byte_sink.hpp"

#include <QCoreApplication>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QJsonDocument>
#include <QMetaObject>
#include <QSysInfo>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <exception>
#include <functional>
#include <limits>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "echo/audio/audio_export.hpp"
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
    std::uint64_t startup_source_frame = 0;
};

struct AssemblyJob {
    QString assembly_id;
    qint64 revision_id = 0;
    std::vector<PreparedSourceJob> sources;
    echo::audio::AssemblyMixPlan plan;
    std::optional<echo::audio::AssemblyMixPlan> alternate;
    std::size_t primary_source_count = 0;
    std::size_t initial_source_count = 0;

    void for_each_plan(const auto& visit) {
        visit(plan);
        if (alternate)
            visit(*alternate);
    }
};

constexpr std::uint64_t first_buffer_millis = 250;
constexpr std::uint64_t startup_lookahead_millis = 8000;
// 24 MiB per cold mix at 48 kHz stereo PCM24, spent in playback-deadline order.
constexpr std::uint64_t startup_resident_frames = (24 * 1024 * 1024) / 6;

std::uint64_t
preparation_context_start(const echo::audio::AssemblyMixPlan& plan, std::uint64_t play_millis) {
    const auto history = plan.keep_window_history ? plan.render_start_millis : play_millis;
    return history - std::min(history, std::uint64_t{echo::audio::kMaximumAssemblyWarmupMillis});
}

void attach_preparing_sources(AssemblyJob& job, std::uint64_t first_play_millis) {
    QHash<QString, std::shared_ptr<echo::audio::PreparedPcmSource>> sources;
    for (auto& source : job.sources) {
        source.preparing_source =
            std::make_shared<echo::audio::PreparedPcmSource>(source.prepared_path.toStdString());
        sources.insert(source.prepared_path, source.preparing_source);
    }
    // Reserve the first work for the audible start. Keep the extra startup
    // workers available for the next few clip boundaries, which the player
    // can reach while longer sources are still being prepared.
    QSet<QString> primary_sources, initial_sources;
    QHash<QString, std::uint64_t> source_deadlines, startup_source_frames;
    QHash<QString, std::pair<std::uint64_t, std::uint64_t>> resident_ranges;
    job.for_each_plan([&](auto& plan) {
        const auto context = preparation_context_start(plan, first_play_millis);
        for (auto& track : plan.tracks) {
            for (auto& clip : track.clips) {
                const auto path = QString::fromStdString(clip.path);
                clip.preparing_source = sources.value(path);
                const auto end =
                    clip.timeline_start_millis + clip.source_end_millis - clip.source_start_millis;
                if (end <= context)
                    continue;
                const auto deadline = std::max(first_play_millis, clip.timeline_start_millis);
                const auto audible_end =
                    std::min(end, first_play_millis + startup_lookahead_millis);
                if (!job.alternate && deadline < audible_end) {
                    const auto first =
                        clip.source_start_millis + deadline - clip.timeline_start_millis;
                    const auto last = first + audible_end - deadline;
                    if (auto range = resident_ranges.find(path); range != resident_ranges.end()) {
                        range->first = std::min(range->first, first);
                        range->second = std::max(range->second, last);
                    } else {
                        resident_ranges.insert(path, {first, last});
                    }
                }
                const auto existing = source_deadlines.constFind(path);
                if (existing == source_deadlines.cend() || deadline < *existing)
                    source_deadlines.insert(path, deadline);
                if (deadline >= first_play_millis + first_buffer_millis)
                    continue;
                initial_sources.insert(path);
                if (&plan == &job.plan) {
                    primary_sources.insert(path);
                    if (!job.alternate) {
                        const auto first = (clip.source_start_millis
                                            + std::max(context, clip.timeline_start_millis)
                                            - clip.timeline_start_millis)
                                           * 48;
                        const auto previous = startup_source_frames.constFind(path);
                        if (previous == startup_source_frames.cend() || first < *previous)
                            startup_source_frames.insert(path, first);
                    }
                }
            }
        }
    });
    for (auto& source : job.sources)
        source.startup_source_frame = startup_source_frames.value(source.prepared_path);
    const auto first_alternate_source =
        std::stable_partition(job.sources.begin(), job.sources.end(), [&](const auto& source) {
            return primary_sources.contains(source.prepared_path);
        });
    job.primary_source_count =
        static_cast<std::size_t>(first_alternate_source - job.sources.begin());
    const auto first_later_source =
        std::stable_partition(first_alternate_source, job.sources.end(), [&](const auto& source) {
            return initial_sources.contains(source.prepared_path);
        });
    const auto deadline = [&](const auto& source) {
        return source_deadlines.value(
            source.prepared_path,
            std::numeric_limits<std::uint64_t>::max()
        );
    };
    const auto first_nonurgent =
        std::stable_partition(first_later_source, job.sources.end(), [&](const auto& source) {
            return deadline(source) < first_play_millis + startup_lookahead_millis;
        });
    std::stable_sort(first_later_source, first_nonurgent, [&](const auto& a, const auto& b) {
        return deadline(a) < deadline(b);
    });
    job.initial_source_count = static_cast<std::size_t>(first_nonurgent - job.sources.begin());
    auto remaining = startup_resident_frames;
    for (auto it = job.sources.begin(); it != first_nonurgent && remaining > 0; ++it) {
        const auto range = resident_ranges.constFind(it->prepared_path);
        if (range == resident_ranges.cend())
            continue;
        const auto length = std::min(startup_lookahead_millis, range->second - range->first);
        const auto frames = std::min(remaining, length * 48);
        it->preparing_source->retain_startup_frames(range->first * 48, frames);
        remaining -= frames;
    }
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
    const std::function<void(double)>& progress,
    const std::function<bool()>& primary_is_audible
) {
    constexpr std::size_t regular_workers = 3;
    constexpr std::size_t max_startup_workers = 8;
    const auto count = job.sources.size();
    if (count == 0)
        return 0;
    const std::size_t hardware_threads = std::thread::hardware_concurrency();
    const auto startup_budget = std::min(max_startup_workers, hardware_threads / 2 + 2);
    const auto worker_count = std::min(
        count,
        std::max(regular_workers, std::min(job.initial_source_count, startup_budget))
    );
    const auto primary_workers =
        std::max(regular_workers, std::min(job.primary_source_count, startup_budget));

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

    const auto prepare = [&](std::size_t limit, bool wait_for_primary) {
        try {
            // The normal pool keeps progressing even if the device is unavailable.
            while (wait_for_primary && !cancelled()
                   && next_source.load(std::memory_order_relaxed) < limit && !primary_is_audible())
                std::this_thread::sleep_for(std::chrono::milliseconds(2));
            while (!cancelled()) {
                auto index = next_source.load(std::memory_order_relaxed);
                if (index >= limit)
                    return;
                if (!next_source.compare_exchange_weak(index, index + 1, std::memory_order_relaxed))
                    continue;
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
                    source.preparing_source.get(),
                    source.startup_source_frame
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
        // Extra workers leave once the starting sources and those due soon have
        // been assigned. Only the regular pool continues through the project.
        for (std::size_t worker = 1; worker < worker_count; ++worker)
            workers.emplace_back(
                prepare,
                worker < regular_workers ? count : job.initial_source_count,
                job.alternate && worker >= primary_workers
            );
    } catch (...) {
        preparation_stop.request_stop();
        throw;
    }
    prepare(count, false);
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
    job.for_each_plan([&](auto& plan) {
        for (auto& track : plan.tracks) {
            for (auto& clip : track.clips) {
                const auto path = prepared_paths.constFind(QString::fromStdString(clip.path));
                if (path != prepared_paths.cend() && *path != QString::fromStdString(clip.path)) {
                    clip.path = path->toStdString();
                    clip.preparing_source.reset();
                }
            }
        }
    });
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

void retain_preview_inserts(
    const echo::audio::AssemblyMixPlan& running,
    echo::audio::AssemblyMixPlan& prepared
) {
    // Both plans are from the same preview generation. Source preparation
    // only changes source readiness, not the insert controls edited meanwhile.
    for (std::size_t i = 0; i < prepared.tracks.size(); ++i)
        prepared.tracks[i].inserts = running.tracks[i].inserts;
    for (std::size_t i = 0; i < prepared.buses.size(); ++i)
        prepared.buses[i].inserts = running.buses[i].inserts;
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

std::optional<AssemblyJob> assembly_job(
    const QVariantMap& revision,
    const QString& preparation_root,
    QString& error,
    std::size_t source_offset = 0
) {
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
        auto source = item.toMap();
        const auto clip_id = source.value(QStringLiteral("clipId")).toString();
        if (source.contains(QStringLiteral("unadjustedPreviewMillis"))) {
            // A reviewed take is not registered yet. Project it exactly as an
            // admitted Original with no adjustment revision.
            source = DesktopBackend::assemblyClipSourceForQml(
                echo::desktop::wave_unadjusted_preview_source(
                    clip_id.toStdString(),
                    source.value(QStringLiteral("path")).toString().toStdString(),
                    source.value(QStringLiteral("unadjustedPreviewMillis")).toULongLong()
                )
            );
        }
        source_by_clip.insert(clip_id, source);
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
                        .filePath(
                            QStringLiteral("source-%1.wav").arg(source_offset + job.sources.size())
                        );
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

void attach_alternate(AssemblyJob& primary, AssemblyJob alternate) {
    const auto identity = [](const PreparedSourceJob& source) {
        auto fields = source.identity;
        fields.remove(QStringLiteral("clipId"));
        return QJsonDocument::fromVariant(fields).toJson(QJsonDocument::Compact);
    };
    QHash<QByteArray, QString> shared_sources;
    for (const auto& source : primary.sources)
        shared_sources.insert(identity(source), source.prepared_path);
    QHash<QString, QString> aliases;
    for (auto& source : alternate.sources) {
        const auto shared = shared_sources.constFind(identity(source));
        if (shared == shared_sources.cend())
            primary.sources.push_back(std::move(source));
        else
            aliases.insert(source.prepared_path, *shared);
    }
    for (auto& track : alternate.plan.tracks)
        for (auto& clip : track.clips)
            if (const auto shared = aliases.constFind(QString::fromStdString(clip.path));
                shared != aliases.cend())
                clip.path = shared->toStdString();
    primary.alternate = std::move(alternate.plan);
}

bool restrict_mix_range(
    echo::audio::AssemblyMixPlan& plan,
    std::uint64_t start,
    std::uint64_t end,
    QHash<QString, std::uint64_t>& source_ends
) {
    plan.render_start_millis = start;
    plan.render_end_millis = end;
    if (end == 0)
        return true;
    // The mixer reads sources before the requested window to warm up inserts.
    const auto warmup_start =
        start - std::min(start, std::uint64_t{echo::audio::kMaximumAssemblyWarmupMillis});
    bool in_bounds = false;
    for (const auto& track : plan.tracks) {
        for (const auto& clip : track.clips) {
            const auto clip_end =
                clip.timeline_start_millis + clip.source_end_millis - clip.source_start_millis;
            in_bounds |= clip_end >= end;
            if (clip.timeline_start_millis >= end || clip_end <= warmup_start)
                continue;
            auto& source_end = source_ends[QString::fromStdString(clip.path)];
            source_end = std::max(
                source_end,
                clip.source_start_millis + std::min(end, clip_end) - clip.timeline_start_millis
            );
        }
    }
    return in_bounds;
}

QVariantMap measure_preview_impact(
    const AssemblyJob& job,
    const QVariantList& edited_ranges,
    const echo::audio::OfflineRenderCallbacks& callbacks,
    std::optional<std::uint64_t> audition_end_frame
) {
    constexpr std::uint64_t frames_per_millis = 48;
    std::vector<echo::audio::AssemblyFrameRange> ranges;
    ranges.reserve(static_cast<std::size_t>(edited_ranges.size()));
    for (const auto& entry : edited_ranges) {
        const auto range = entry.toMap();
        bool start_valid, end_valid;
        const auto start = range.value(QStringLiteral("start_ms")).toULongLong(&start_valid);
        const auto end = range.value(QStringLiteral("end_ms")).toULongLong(&end_valid);
        if (!start_valid || !end_valid || end <= start
            || end > echo::audio::kMaximumAssemblyDurationMillis)
            throw std::invalid_argument("invalid mix impact edit range");
        ranges.push_back({start * frames_per_millis, end * frames_per_millis});
    }
    const auto impact = echo::audio::AudioExporter::measure_assembly_impact(
        job.plan,
        *job.alternate,
        ranges,
        callbacks,
        audition_end_frame
    );
    QVariantList outside;
    for (const auto& range : impact.outside_differences)
        outside.push_back(
            QVariantMap{
                {QStringLiteral("start_frame"), static_cast<qulonglong>(range.start_frame)},
                {QStringLiteral("end_frame"), static_cast<qulonglong>(range.end_frame)}
            }
        );
    QVariantMap result{
        {QStringLiteral("outside"), outside},
        {QStringLiteral("outside_frames"), static_cast<qulonglong>(impact.outside_frame_count)},
        {QStringLiteral("window_start_frame"), static_cast<qulonglong>(impact.window.start_frame)},
        {QStringLiteral("window_end_frame"), static_cast<qulonglong>(impact.window.end_frame)}
    };
    if (audition_end_frame) {
        result.insert(QStringLiteral("project_wide"), true);
        if (impact.first_difference_after_preview)
            result.insert(
                QStringLiteral("tail_cue_frame"),
                static_cast<qulonglong>(*impact.first_difference_after_preview)
            );
    }
    return result;
}

QByteArray impact_renderer_identity(const echo::audio::OfflineRenderCallbacks& callbacks) {
    // A cached result belongs to this implementation of the export and the
    // platform on which it ran. Never reuse it after replacing the executable.
    static const auto renderer = PreparedAssemblySourceCache::sourceDigest(
                                     QCoreApplication::applicationFilePath(),
                                     callbacks
                                 )
                                     .toHex()
                                 + '|' + QSysInfo::currentCpuArchitecture().toUtf8() + '|'
                                 + QSysInfo::kernelVersion().toUtf8() + '|' + qVersion();
    return renderer;
}

} // namespace

SoundAssemblyController::SoundAssemblyController(
    DesktopBackend& backend,
    PlaybackController& player,
    QObject* parent
) :
    QObject(parent), backend_(backend), player_(player),
    preview_directory_(QDir::temp().filePath(QStringLiteral("echo-assembly-XXXXXX"))),
    audition_loudness_(std::make_unique<AssemblyAuditionLoudness>([this] {
        const auto& match = audition_loudness_->match();
        player_.setAssemblyAuditionGains(
            match ? match->first_gain : 1.0F,
            match ? match->alternate_gain : 1.0F
        );
        emit auditionLoudnessChanged();
    })) {
    preview_directory_.setAutoRemove(true);
}

void SoundAssemblyController::sharePreparedSourcesWith(SoundAssemblyController& peer) {
    if (!preview_directory_.isValid() || !peer.preview_directory_.isValid())
        return;
    peer_source_cache_ = QDir(peer.preview_directory_.path()).filePath(QStringLiteral("sources"));
    peer.peer_source_cache_ = QDir(preview_directory_.path()).filePath(QStringLiteral("sources"));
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

void SoundAssemblyController::prepareHandoffPreview(
    const QVariantMap& revision,
    const QVariantMap& alternate,
    qint64 startMillis,
    qint64 endMillis,
    qint64 alternateEndMillis,
    qint64 firstPlayMillis,
    const QVariantList& editedRanges,
    bool keepWindowHistory
) {
    if (alternate.isEmpty()) {
        prepareRangePreview(revision, startMillis, endMillis, firstPlayMillis);
        return;
    }
    if (startMillis < 0 || endMillis <= startMillis || alternateEndMillis <= startMillis
        || firstPlayMillis < startMillis || firstPlayMillis >= endMillis) {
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
        firstPlayMillis,
        false,
        AlternatePreview{alternate, alternateEndMillis, editedRanges, keepWindowHistory, {}}
    );
}

void SoundAssemblyController::measureHandoffImpact(
    const QVariantMap& revision,
    const QVariantMap& alternate,
    const QVariantList& editedRanges,
    qint64 auditionEndMillis,
    bool portable,
    const QVariantMap& saved
) {
    if (alternate.isEmpty() || editedRanges.isEmpty() || auditionEndMillis <= 0
        || static_cast<std::uint64_t>(auditionEndMillis)
               > echo::audio::kMaximumAssemblyDurationMillis) {
        reject(tr("The preview range is invalid."));
        return;
    }
    if (!preview_directory_.isValid()) {
        reject(tr("Cannot create the private assembly preview directory."));
        return;
    }
    auto input = AssemblyImpactCache::capture(revision, alternate, editedRanges, auditionEndMillis);
    if (input) {
        const auto cached = impact_cache_.find(*input);
        if (!cached.isEmpty()) {
            stopWorker();
            const auto generation = generation_.load();
            running_ = false;
            progress_ = 1.0;
            error_text_.clear();
            emit progressChanged();
            emit stateChanged();
            if (generation_.load() == generation)
                emit previewImpactMeasured(cached);
            return;
        }
    }
    start(
        revision,
        preview_directory_.path(),
        true,
        false,
        0,
        0,
        std::nullopt,
        -1,
        false,
        AlternatePreview{
            alternate,
            0,
            editedRanges,
            false,
            static_cast<std::uint64_t>(auditionEndMillis) * 48,
            std::move(input),
            portable ? std::optional(PortableImpact{alternate, saved}) : std::nullopt
        }
    );
}

QVariantMap SoundAssemblyController::cachedHandoffImpact(
    const QVariantMap& revision,
    const QVariantMap& alternate,
    const QVariantList& editedRanges,
    qint64 auditionEndMillis
) {
    if (impact_cache_.empty())
        return {};
    const auto input =
        AssemblyImpactCache::capture(revision, alternate, editedRanges, auditionEndMillis);
    return input ? impact_cache_.find(*input) : QVariantMap{};
}

bool SoundAssemblyController::handoffImpactIsCurrent(const QString& receipt) const {
    return impact_cache_.current(receipt);
}

void SoundAssemblyController::clearHandoffImpactCache() {
    cancel();
    impact_cache_.clear();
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

void SoundAssemblyController::renderReference(
    const QVariantMap& revision,
    const QUrl& destination,
    qint64 startMillis,
    qint64 endMillis
) {
    if (!destination.isLocalFile() || startMillis < 0 || endMillis <= startMillis) {
        reject(tr("Choose a valid range for the reference mix."));
        return;
    }
    start(
        revision,
        destination.toLocalFile(),
        false,
        false,
        startMillis,
        endMillis,
        std::nullopt,
        -1,
        true
    );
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
    qint64 firstPlayMillis,
    bool privateReference,
    std::optional<AlternatePreview> alternate
) {
    echo::audio::AudioExportProfile profile;
    try {
        const QVariantMap reference_options{
            {QStringLiteral("format"), QStringLiteral("wav_pcm16")}
        };
        profile = AudioExportOptions::profile(
            privateReference            ? reference_options
            : preview || preserveMemory ? QVariantMap{}
                                        : export_options_
        );
        if (!preview && !preserveMemory && !privateReference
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
    const bool replace_existing = QFileInfo(destination).isFile();
    stopWorker();
    if (preview && !(alternate && alternate->audition_end_frame)) {
        preview_plan_.reset();
        alternate_preview_plan_.reset();
        preview_revision_.clear();
        player_.stop();
        if (alternate)
            player_.armFirstDeviceReadTiming();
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

    if (alternate) {
        auto comparison = assembly_job(
            alternate->revision,
            preparation_root,
            projection_error,
            projected->sources.size()
        );
        if (!comparison) {
            QDir(preparation_root).removeRecursively();
            reject(projection_error);
            return;
        }
        attach_alternate(*projected, std::move(*comparison));
        projected->plan.keep_window_history = alternate->keep_window_history;
        projected->alternate->keep_window_history = alternate->keep_window_history;
    }

    QHash<QString, std::uint64_t> source_ends;
    const auto start = static_cast<std::uint64_t>(startMillis);
    if (!restrict_mix_range(
            projected->plan,
            start,
            static_cast<std::uint64_t>(endMillis),
            source_ends
        )
        || (alternate
            && !restrict_mix_range(
                *projected->alternate,
                start,
                static_cast<std::uint64_t>(alternate->end_millis),
                source_ends
            ))) {
        QDir(preparation_root).removeRecursively();
        reject(tr("The selected range extends beyond the mix."));
        return;
    }
    if (endMillis > 0) {
        for (auto& source : projected->sources)
            source.required_end_millis = source_ends.value(source.prepared_path);
        std::erase_if(projected->sources, [](const PreparedSourceJob& source) {
            return source.required_end_millis == 0;
        });
    }
    std::optional<echo::audio::AssemblyMixPlan> early_plan, early_alternate;
    std::shared_ptr<std::atomic_bool> source_preparation;
    if (firstPlayMillis >= 0) {
        attach_preparing_sources(*projected, static_cast<std::uint64_t>(firstPlayMillis));
        early_plan = projected->plan;
        early_alternate = projected->alternate;
        source_preparation = std::make_shared<std::atomic_bool>(true);
    }
    running_ = true;
    delivering_ = !preview && !preserveMemory && !privateReference;
    cancel_requested_ = false;
    export_cancelled_ = false;
    has_result_ = false;
    mix_loudness_.reset();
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
    auto impact_input = alternate ? std::move(alternate->impact_input) : std::nullopt;
    auto portable_impact = alternate ? std::move(alternate->portable_impact) : std::nullopt;
    worker_ = std::jthread([this,
                            revision,
                            generation,
                            destination,
                            replace_existing,
                            preview,
                            preserveMemory,
                            privateReference,
                            stems,
                            profile,
                            preparation_root,
                            source_preparation,
                            edited_ranges =
                                alternate ? std::move(alternate->edited_ranges) : QVariantList{},
                            audition_end_frame =
                                alternate ? alternate->audition_end_frame : std::nullopt,
                            impact_input = std::move(impact_input),
                            portable_impact = std::move(portable_impact),
                            pinned_sources,
                            job = std::move(*projected)](std::stop_token stop_token) mutable {
        [[maybe_unused]] const AssemblyRenderActivity activity(
            stems.has_value() || audition_end_frame.has_value()
        );
        PreparedAssemblySourceCache source_cache(
            QDir(preview_directory_.path()).filePath(QStringLiteral("sources")),
            peer_source_cache_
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
            const auto report_progress = [this, generation](double overall) {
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
            };
            const auto finish_preview = [&](QVariantMap mix_impact, int reused_sources) {
                if (!source_preparation)
                    QDir(preparation_root).removeRecursively();
                QMetaObject::invokeMethod(
                    this,
                    [this,
                     generation,
                     revision,
                     plan = std::move(job.plan),
                     alternate_plan = std::move(job.alternate),
                     mix_impact = std::move(mix_impact),
                     impact_input = std::move(impact_input),
                     analysis_only = audition_end_frame.has_value(),
                     reused_sources]() mutable {
                        if (generation_.load() != generation)
                            return;
                        if (!analysis_only) {
                            if (preview_preparation_ && preview_plan_) {
                                retain_preview_inserts(*preview_plan_, plan);
                                if (alternate_preview_plan_ && alternate_plan)
                                    retain_preview_inserts(
                                        *alternate_preview_plan_,
                                        *alternate_plan
                                    );
                            } else {
                                preview_revision_ = revision;
                            }
                            preview_plan_ = std::move(plan);
                            alternate_preview_plan_ = std::move(alternate_plan);
                        }
                        if (impact_input
                            && !impact_cache_.remember(std::move(*impact_input), mix_impact))
                            mix_impact = {{QStringLiteral("unavailable"), true}};
                        preview_preparation_.reset();
                        running_ = false;
                        reused_source_count_ = reused_sources;
                        progress_ = 1.0;
                        // The UI owns admission to playback and its initial seek.
                        emit progressChanged();
                        emit stateChanged();
                        if (!mix_impact.isEmpty() && generation_.load() == generation)
                            emit previewImpactMeasured(mix_impact);
                    },
                    Qt::QueuedConnection
                );
            };
            QString portable_key;
            if (portable_impact && impact_input && audition_end_frame) {
                try {
                    const echo::audio::OfflineRenderCallbacks hashing{.cancelled = [&] {
                        return stop_token.stop_requested();
                    }};
                    portable_key = AssemblyImpactCache::portableFingerprint(
                        revision,
                        std::move(portable_impact->candidate),
                        edited_ranges,
                        static_cast<qint64>(*audition_end_frame),
                        impact_renderer_identity(hashing),
                        [&](const QString& path) {
                            return PreparedAssemblySourceCache::sourceDigest(path, hashing);
                        }
                    );
                    auto restored = AssemblyImpactCache::restorePortable(
                        portable_impact->saved,
                        portable_key,
                        *audition_end_frame,
                        echo::audio::kMaximumAssemblyDurationMillis * 48
                    );
                    if (!restored.isEmpty()) {
                        finish_preview(std::move(restored), 0);
                        return;
                    }
                } catch (const echo::audio::OfflineRenderCancelled&) {
                    throw;
                } catch (const std::runtime_error& error) {
                    qWarning("cannot verify saved mix impact: %s", error.what());
                }
            }
            const double preparation_share = audition_end_frame ? 0.30
                                             : preview          ? 1.0
                                             : stems            ? 0.25
                                                                : 0.6;
            preparing_sources = true;
            const auto preparation_begin = std::chrono::steady_clock::now();
            const int reused_sources = prepare_assembly_sources(
                job,
                source_cache,
                space,
                stop_token,
                [&](double value) { report_progress(preparation_share * value); },
                [this] { return player_.firstDeviceReadWallMillis() > 0; }
            );
            if (source_preparation)
                source_preparation->store(false, std::memory_order_relaxed);
            preparing_sources = false;
            const auto preparation_end = std::chrono::steady_clock::now();

            if (preview) {
                if (stop_token.stop_requested())
                    throw echo::audio::OfflineRenderCancelled();
                job.for_each_plan([&](const auto& plan) {
                    for (const auto& track : plan.tracks)
                        for (const auto& clip : track.clips)
                            pinned_sources.insert(QString::fromStdString(clip.path));
                });
                source_cache.trim(4ULL * 1024ULL * 1024ULL * 1024ULL, pinned_sources);
                QVariantMap mix_impact;
                if (job.alternate && !edited_ranges.isEmpty()) {
                    try {
                        auto last_progress = std::chrono::steady_clock::now();
                        const auto scan_begin = last_progress;
                        if (audition_end_frame)
                            impact_scans_.fetch_add(1, std::memory_order_relaxed);
                        mix_impact = measure_preview_impact(
                            job,
                            edited_ranges,
                            {.cancelled = [&] { return stop_token.stop_requested(); },
                             .progress =
                                 [&](double fraction) {
                                     if (!audition_end_frame)
                                         return;
                                     const auto now = std::chrono::steady_clock::now();
                                     if (now - last_progress >= std::chrono::milliseconds(100)) {
                                         last_progress = now;
                                         report_progress(
                                             preparation_share
                                             + (1.0 - preparation_share) * fraction
                                         );
                                     }
                                 }},
                            audition_end_frame
                        );
                        if (audition_end_frame) {
                            using std::chrono::duration_cast;
                            using std::chrono::milliseconds;
                            mix_impact.insert(
                                QStringLiteral("preparation_ms"),
                                static_cast<qlonglong>(
                                    duration_cast<milliseconds>(preparation_end - preparation_begin)
                                        .count()
                                )
                            );
                            mix_impact.insert(
                                QStringLiteral("scan_ms"),
                                static_cast<qlonglong>(duration_cast<milliseconds>(
                                                           std::chrono::steady_clock::now()
                                                           - scan_begin
                                )
                                                           .count())
                            );
                            mix_impact.insert(QStringLiteral("reused_sources"), reused_sources);
                            if (!portable_key.isEmpty())
                                mix_impact.insert(QStringLiteral("portable_key"), portable_key);
                        }
                    } catch (const echo::audio::OfflineRenderCancelled&) {
                        throw;
                    } catch (const std::exception& error) {
                        qWarning("cannot measure audition mix impact: %s", error.what());
                        mix_impact.insert(QStringLiteral("unavailable"), true);
                    }
                }
                finish_preview(std::move(mix_impact), reused_sources);
                return;
            }

            const auto source_disclosure =
                privateReference
                    ? QString{}
                    : backend_.exportSourceDisclosure(job.assembly_id, job.revision_id);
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
                if (qEnvironmentVariableIsSet("WAVE_DEBUG_DELIVERY_TIMING"))
                    qInfo() << "Wave delivery source preparation ms"
                            << std::chrono::duration_cast<std::chrono::milliseconds>(
                                   preparation_end - preparation_begin
                               )
                                   .count();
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
                        mix_loudness_ = delivery.master_loudness;
                        progress_ = 1.0;
                        emit progressChanged();
                        emit stateChanged();
                    },
                    Qt::QueuedConnection
                );
                return;
            }
            AudioExportFile output(destination, replace_existing);
            if (!output.open()) {
                throw std::runtime_error(output.errorString().toStdString());
            }
            QtRenderByteSink sink(output.device());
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
            if (stop_token.stop_requested())
                throw echo::audio::OfflineRenderCancelled();
            if (!output.commit()) {
                throw std::runtime_error(output.errorString().toStdString());
            }
            QDir(preparation_root).removeRecursively();
            source_cache.trim(4ULL * 1024ULL * 1024ULL * 1024ULL, pinned_sources);
            QString publication_error;
            if (!privateReference) {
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
                    mix_loudness_ = {result.integrated_lufs, result.true_peak_dbtp};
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
                        export_cancelled_ = delivering_;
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
        alternate_preview_plan_ = std::move(early_alternate);
        preview_revision_ = revision;
        preview_preparation_ = std::move(source_preparation);
        emit stateChanged();
    }
}

void SoundAssemblyController::cancel() {
    stopWorker();
    running_ = false;
    export_cancelled_ = false;
    progress_ = 0.0;
    emit progressChanged();
    emit stateChanged();
}

void SoundAssemblyController::cancelExport() {
    if (!exporting() || cancel_requested_ || !worker_.joinable())
        return;
    // Keep the completion callback valid when the file has already been published.
    cancel_requested_ = true;
    worker_.request_stop();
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
    if ((running_ && !preview_preparation_) || !preview_plan_ || startMillis < 0)
        return false;
    if (!player_.playAssembly(*preview_plan_, startMillis, preview_preparation_)) {
        error_text_ = player_.errorText();
        emit stateChanged();
        return false;
    }
    return true;
}
bool SoundAssemblyController::switchHandoffPreview(bool alternate) {
    const auto& plan = alternate ? alternate_preview_plan_ : preview_plan_;
    return plan && player_.switchAssembly(*plan, preview_preparation_, alternate);
}
void SoundAssemblyController::closeHandoffPreview() {
    clearAuditionLoudness();
    player_.stop();
    if (running_)
        cancel();
    preview_plan_.reset();
    alternate_preview_plan_.reset();
    preview_revision_.clear();
}

bool SoundAssemblyController::canMatchAuditionLoudness() const {
    return preview_plan_ && alternate_preview_plan_ && !running_ && !preview_preparation_;
}

void SoundAssemblyController::matchAuditionLoudness() {
    if (canMatchAuditionLoudness() && player_.isActive())
        audition_loudness_->measure(*preview_plan_, *alternate_preview_plan_, player_.position());
}

void SoundAssemblyController::clearAuditionLoudness() {
    audition_loudness_->clear();
}

QVariantMap SoundAssemblyController::auditionLoudness() const {
    const auto& match = audition_loudness_->match();
    if (!match)
        return audition_loudness_->measuring() ? QVariantMap{{QStringLiteral("measuring"), true}}
                                               : QVariantMap{};
    return {
        {QStringLiteral("available"), match->available},
        {QStringLiteral("firstLufs"), match->first_lufs},
        {QStringLiteral("alternateLufs"), match->alternate_lufs},
        {QStringLiteral("firstTrimDb"), 20.0F * std::log10(match->first_gain)},
        {QStringLiteral("alternateTrimDb"), 20.0F * std::log10(match->alternate_gain)},
        {QStringLiteral("startMillis"), match->start_millis},
        {QStringLiteral("endMillis"), match->end_millis}
    };
}

bool SoundAssemblyController::previewFaderGain(const QString& stripId, bool bus, int centibels) {
    if (running_ || !preview_plan_ || centibels < -2400 || centibels > 1200)
        return false;
    auto controls = echo::audio::assembly_mix_controls(*preview_plan_);
    const auto strips =
        preview_revision_.value(bus ? QStringLiteral("buses") : QStringLiteral("tracks")).toList();
    const auto count = bus ? controls.bus_count : controls.track_count;
    if (static_cast<std::size_t>(strips.size()) != count)
        return false;
    for (std::size_t index = 0; index < count; ++index) {
        if (strips[static_cast<qsizetype>(index)].toMap().value(QStringLiteral("id")).toString()
            != stripId)
            continue;
        if (bus)
            controls.buses[index].gain_centibels = static_cast<std::int16_t>(centibels);
        else
            controls.tracks[index].gain_centibels = static_cast<std::int16_t>(centibels);
        return player_.updateAssemblyMix(controls);
    }
    return false;
}

bool SoundAssemblyController::editPreviewDynamics(
    const QString& stripId,
    bool bus,
    int slot,
    const QVariantMap& node,
    bool alternate,
    bool commit,
    bool updatePlayback
) {
    auto& plan = alternate ? alternate_preview_plan_ : preview_plan_;
    if ((running_ && !preview_preparation_) || !plan || slot < 0)
        return false;
    const auto strips_key = bus ? QStringLiteral("buses") : QStringLiteral("tracks");
    auto strips = preview_revision_.value(strips_key).toList();
    const auto index =
        std::ranges::find_if(
            strips,
            [&](const auto& item) {
                return item.toMap().value(QStringLiteral("id")).toString() == stripId;
            }
        )
        - strips.begin();
    const auto strip = static_cast<std::size_t>(index);
    if (strip >= (bus ? plan->buses.size() : plan->tracks.size()) || index == strips.size())
        return false;
    auto& inserts = bus ? plan->buses[strip].inserts : plan->tracks[strip].inserts;
    if (static_cast<std::size_t>(slot) >= inserts.size())
        return false;
    auto& insert = inserts[static_cast<std::size_t>(slot)];
    if (insert.enabled != node.value(QStringLiteral("enabled")).toBool())
        return false;
    auto strip_values = strips[index].toMap();
    auto authored = strip_values.value(QStringLiteral("inserts")).toList();
    if (slot >= authored.size())
        return false;
    const auto* compressor =
        std::get_if<echo::audio::AssemblySidechainCompressor>(&insert.settings);
    const auto key_id = QStringLiteral("keyTrackId");
    if (compressor
        && authored[slot].toMap().value(key_id).toString() != node.value(key_id).toString())
        return false;
    const auto settings = projectAssemblyDynamicsInsert(
        node,
        compressor ? compressor->key_track_index : std::nullopt
    );
    if (!settings)
        return false;
    return std::visit(
        [&](const auto& value) {
            using Settings = std::decay_t<decltype(value)>;
            if (!std::holds_alternative<Settings>(insert.settings))
                return false;
            if (updatePlayback && insert.enabled && (!compressor || compressor->key_track_index)
                && !player_.updateAssemblyDynamics(
                    {{bus, strip, static_cast<std::size_t>(slot)}, value}
                ))
                return false;
            if (alternate_preview_plan_ && (updatePlayback || commit))
                clearAuditionLoudness();
            if (commit) {
                insert.settings = value;
                if (!alternate) {
                    authored[slot] = node;
                    strip_values.insert(QStringLiteral("inserts"), std::move(authored));
                    strips[index] = std::move(strip_values);
                    preview_revision_.insert(strips_key, std::move(strips));
                }
            }
            return true;
        },
        *settings
    );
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
    return mix_loudness_.value_or(echo::audio::OfflineLoudnessResult{}).integrated_lufs;
}
qreal SoundAssemblyController::truePeakDbtp() const {
    return mix_loudness_.value_or(echo::audio::OfflineLoudnessResult{}).true_peak_dbtp;
}
QString SoundAssemblyController::errorText() const {
    return error_text_;
}

void SoundAssemblyController::stopWorker() {
    clearAuditionLoudness();
    generation_.fetch_add(1);
    if (worker_.joinable()) {
        worker_.request_stop();
        discardPreparingPlayback();
        worker_.join();
    }
}

void SoundAssemblyController::discardPreparingPlayback() {
    if (!preview_preparation_)
        return;
    preview_preparation_.reset();
    preview_plan_.reset();
    alternate_preview_plan_.reset();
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
