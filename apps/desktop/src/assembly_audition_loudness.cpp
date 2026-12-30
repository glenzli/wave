#include "assembly_audition_loudness.hpp"

#include "echo/audio/assembly_mixer.hpp"
#include "echo/audio/assembly_playback.hpp"
#include "echo/audio/offline_loudness_analyzer.hpp"
#include "echo/audio/output_guard.hpp"

#include <QtConcurrentRun>
#include <algorithm>
#include <cmath>

namespace {
using namespace echo::audio;

OfflineLoudnessAnalyzer
analyze(const AssemblyMixPlan& plan, const std::shared_ptr<const std::atomic_bool>& cancellation) {
    AssemblyMixer mixer(plan, use_short_assembly_device_blocks(plan, true));
    OutputGuard guard(48'000);
    OfflineLoudnessAnalyzer analyzer(48'000, 2);
    const OfflineRenderCallbacks callbacks{.cancelled = [&] {
        return cancellation->load(std::memory_order_relaxed);
    }};
    std::array<float, AssemblyMixer::block_frames * 2> guarded{};
    for (auto samples = mixer.next(callbacks, false); !samples.empty();
         samples = mixer.next(callbacks, false)) {
        std::copy(samples.begin(), samples.end(), guarded.begin());
        guard.process_interleaved(guarded.data(), samples.size() / 2, 2);
        analyzer.process_interleaved(guarded.data(), samples.size() / 2, 2);
    }
    return analyzer;
}

AssemblyAuditionLoudness::Match measure_pair(
    AssemblyMixPlan first,
    AssemblyMixPlan alternate,
    qint64 position,
    const std::shared_ptr<const std::atomic_bool>& cancellation
) {
    // A short selection uses its full duration. Long comparisons use an identical
    // window at the current cue and never require a full-project loudness pass.
    constexpr std::uint64_t kMaximumReferenceMillis = 20'000;
    const auto start = std::max(first.render_start_millis, alternate.render_start_millis);
    const auto end = std::min(first.render_end_millis, alternate.render_end_millis);
    if (end <= start || end - start < 400)
        return {};
    const auto length = std::min(end - start, kMaximumReferenceMillis);
    const auto cue =
        std::min(start + static_cast<std::uint64_t>(std::max<qint64>(position, 0)), end - length);
    first.render_start_millis = alternate.render_start_millis = cue;
    first.render_end_millis = alternate.render_end_millis = cue + length;

    AssemblyAuditionLoudness::Match result;
    result.start_millis = static_cast<qint64>(cue);
    result.end_millis = static_cast<qint64>(cue + length);
    try {
        auto a = analyze(first, cancellation);
        auto b = analyze(alternate, cancellation);
        result.first_lufs = a.integrated_lufs();
        result.alternate_lufs = b.integrated_lufs();
        const auto target = std::min(result.first_lufs, result.alternate_lufs);
        if (target <= -70.0F)
            return result;
        const bool first_louder = result.first_lufs > result.alternate_lufs;
        const auto& louder = first_louder ? a : b;
        const auto original = std::max(result.first_lufs, result.alternate_lufs);
        // Account for any gate membership changes due to the fixed attenuation.
        auto gain = std::pow(10.0F, (target - original) / 20.0F);
        for (int step = 0; step < 4; ++step) {
            const auto delta = target - louder.integrated_lufs(gain);
            if (std::abs(delta) <= 0.1F) {
                (first_louder ? result.first_gain : result.alternate_gain) = gain;
                result.available = true;
                break;
            }
            gain = std::min(1.0F, gain * std::pow(10.0F, delta / 20.0F));
        }
    } catch (const std::exception&) {
        // The currently playing comparison remains usable if analysis was cancelled
        // or its prepared PCM expired.
    }
    return result;
}
} // namespace

AssemblyAuditionLoudness::AssemblyAuditionLoudness(std::function<void()> changed) :
    changed_(std::move(changed)) {}

AssemblyAuditionLoudness::~AssemblyAuditionLoudness() {
    if (cancellation_)
        cancellation_->store(true, std::memory_order_relaxed);
}

void AssemblyAuditionLoudness::clear() {
    if (!watcher_ && !match_)
        return;
    if (watcher_) {
        cancellation_->store(true, std::memory_order_relaxed);
        QObject::disconnect(watcher_, nullptr, this, nullptr);
        watcher_->deleteLater();
        watcher_ = nullptr;
        cancellation_.reset();
    }
    match_.reset();
    changed_();
}

void AssemblyAuditionLoudness::measure(
    echo::audio::AssemblyMixPlan first,
    echo::audio::AssemblyMixPlan alternate,
    qint64 position_millis
) {
    if (measuring() || match_)
        return;
    cancellation_ = std::make_shared<std::atomic_bool>(false);
    auto* watcher = new QFutureWatcher<Match>(this);
    watcher_ = watcher;
    connect(
        watcher,
        &QFutureWatcher<Match>::finished,
        this,
        [this, watcher, token = cancellation_] {
            if (cancellation_ != token)
                return;
            match_ = watcher->result();
            watcher_ = nullptr;
            watcher->deleteLater();
            cancellation_.reset();
            changed_();
        }
    );
    watcher->setFuture(
        QtConcurrent::run([first = std::move(first),
                           alternate = std::move(alternate),
                           position_millis,
                           token = cancellation_]() mutable {
            return measure_pair(std::move(first), std::move(alternate), position_millis, token);
        })
    );
    changed_();
}
