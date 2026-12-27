#include "dialogue_analysis.hpp"

#include "echo/audio/playback.hpp"
#include "playback_adjustment_projection.hpp"
#include <QHash>
#include <QSet>
#include <QtConcurrentRun>
#include <algorithm>
#include <cmath>
#include <span>
#include <stdexcept>
#include <vector>

namespace {
constexpr quint64 framesPerMillis = 48;
constexpr quint64 blockFrames = 20 * framesPerMillis;

double decibels(double amplitude) {
    return std::round(200.0 * std::log10(std::max(amplitude, 1e-6))) / 10.0;
}

struct ClipMeasurement {
    QString id;
    quint64 first;
    quint64 end;
    quint64 timelineFirst;
    quint64 windowFrames;
    quint64 windowStart = first;
    quint64 count = 0;
    quint64 blockCount = 0;
    double power = 0.0;
    double blockPower = 0.0;
    double peak = 0.0;
    std::vector<double> blocks = {};
    QVariantList windows = {};

    void finishBlock() {
        if (!blockCount)
            return;
        blocks.push_back(std::sqrt(blockPower / static_cast<double>(blockCount)));
        blockCount = 0;
        blockPower = 0.0;
    }

    void finishWindow() {
        finishBlock();
        std::sort(blocks.begin(), blocks.end());
        const auto lastBlock = blocks.size() - 1;
        windows.append(QVariant(
            QVariantList{
                static_cast<qulonglong>(timelineFirst + (windowStart - first) / framesPerMillis),
                static_cast<qulonglong>(
                    timelineFirst + (windowStart + count - first) / framesPerMillis
                ),
                decibels(std::sqrt(power / static_cast<double>(count))),
                decibels(blocks[lastBlock / 5]),
                decibels(blocks[lastBlock * 4 / 5]),
                decibels(peak),
            }
        ));
        windowStart += count;
        count = 0;
        power = 0.0;
        peak = 0.0;
        blocks.clear();
    }

    void add(std::span<const float> pcm) {
        for (std::size_t sample = 0; sample < pcm.size(); sample += 2) {
            const double left = pcm[sample], right = pcm[sample + 1];
            const double energy = (left * left + right * right) / 2.0;
            power += energy;
            blockPower += energy;
            peak = std::max({peak, std::abs(left), std::abs(right)});
            ++count;
            if (++blockCount == blockFrames)
                finishBlock();
            if (count == windowFrames || windowStart + count == end)
                finishWindow();
        }
    }
};

struct MeasuredSource {
    QVariantMap source;
    std::vector<ClipMeasurement> clips;
};

QVariantList measureClips(
    const QVariantMap& revision,
    const QStringList& ids,
    const QVariantMap& range,
    const std::atomic_bool& stop
) {
    const QSet<QString> wanted(ids.begin(), ids.end());
    QHash<QString, QVariantMap> pins;
    for (const auto& value : revision.value("clipSources").toList()) {
        const auto source = value.toMap();
        pins.insert(source.value("clipId").toString(), source);
    }
    QHash<QString, MeasuredSource> sources;
    const quint64 windowsPerClip = std::max<quint64>(60, 480 / static_cast<quint64>(ids.size()));
    const quint64 windowBudgetMillis = windowsPerClip * 1000;
    for (const auto& track : revision.value("tracks").toList()) {
        for (const auto& value : track.toMap().value("clips").toList()) {
            const auto clip = value.toMap();
            const auto id = clip.value("id").toString();
            if (!wanted.contains(id))
                continue;
            const auto start = clip.value("timelineStartMillis").toULongLong();
            const auto sourceStart = clip.value("sourceStartMillis").toULongLong();
            const auto sourceEnd = clip.value("sourceEndMillis").toULongLong();
            if (sourceEnd <= sourceStart)
                continue;
            const auto first =
                range.isEmpty() ? start : std::max(start, range.value("startMs").toULongLong());
            const auto end =
                range.isEmpty()
                    ? start + sourceEnd - sourceStart
                    : std::min(start + sourceEnd - sourceStart, range.value("endMs").toULongLong());
            if (end <= first)
                continue;
            const auto pin = pins.value(id);
            const auto path = pin.value("path").toString();
            if (path.isEmpty())
                throw std::runtime_error("the pinned dialogue source is unavailable");
            const auto key = path + QChar(0x1f) + pin.value("adjustmentRevisionId").toString();
            auto& group = sources[key];
            group.source = pin;
            const auto window = (end - first + windowBudgetMillis - 1) / windowBudgetMillis * 1000;
            group.clips.push_back(
                {id,
                 (sourceStart + first - start) * framesPerMillis,
                 (sourceStart + end - start) * framesPerMillis,
                 first,
                 window * framesPerMillis}
            );
        }
    }
    QVariantList evidence;
    std::vector<float> pcm(8192);
    for (auto& group : sources) {
        if (stop.load())
            return {};
        const auto adjustment = PlaybackAdjustmentProjection::fromAssetMap(group.source);
        if (!adjustment)
            throw std::runtime_error("the pinned dialogue processing is unavailable");
        echo::audio::PlaybackSession session(
            group.source.value("path").toString().toStdString(),
            *adjustment,
            {.apply_output_guard = false,
             .collect_metering = false,
             .offline_buffering = true,
             .fixed_adjustment = true}
        );
        quint64 limit = 0;
        for (const auto& clip : group.clips)
            limit = std::max(limit, clip.end);
        if (session.sample_rate() != 48000 || session.channel_count() != 2
            || session.output_frame_count() < limit)
            throw std::runtime_error("the pinned dialogue range is unavailable");
        quint64 position = 0;
        while (position < limit && !stop.load()) {
            const auto count = session.read_for_render(pcm.data(), pcm.size() / 2);
            if (!count) {
                if (session.is_stopped() || session.is_ended())
                    throw std::runtime_error("dialogue decoding stopped before the selected range");
                continue;
            }
            for (auto& clip : group.clips) {
                const auto first = std::max(position, clip.first);
                const auto end = std::min(position + count, clip.end);
                if (end > first)
                    clip.add(
                        std::span<const float>(
                            pcm.data() + (first - position) * 2,
                            (end - first) * 2
                        )
                    );
            }
            position += count;
        }
        for (auto& clip : group.clips)
            evidence.append(
                QVariantMap{{"clip_id", clip.id}, {"windows", std::move(clip.windows)}}
            );
    }
    return evidence;
}
} // namespace

DialogueAnalysis::DialogueAnalysis(QObject* parent) : QObject(parent) {
    connect(&watcher_, &QFutureWatcher<Result>::finished, this, [this] {
        const auto result = watcher_.result();
        const auto cancelled = stop_->load();
        stop_.reset();
        emit finished(
            result.clips,
            cancelled ? tr("Dialogue analysis was cancelled.") : result.error
        );
        emit runningChanged();
    });
}

DialogueAnalysis::~DialogueAnalysis() {
    cancel();
    watcher_.waitForFinished();
}

bool DialogueAnalysis::measure(
    const QVariantMap& revision,
    const QStringList& clips,
    const QVariantMap& range
) {
    if (stop_ || clips.isEmpty() || clips.size() > 24)
        return false;
    stop_ = std::make_shared<std::atomic_bool>(false);
    watcher_.setFuture(QtConcurrent::run([revision, clips, range, stop = stop_] {
        Result result;
        try {
            result.clips = measureClips(revision, clips, range, *stop);
            if (result.clips.isEmpty())
                result.error = tr("No selected dialogue could be measured.");
        } catch (const std::exception& error) {
            result.error = QString::fromUtf8(error.what());
        }
        return result;
    }));
    emit runningChanged();
    return true;
}

void DialogueAnalysis::cancel() {
    if (stop_)
        stop_->store(true);
}
