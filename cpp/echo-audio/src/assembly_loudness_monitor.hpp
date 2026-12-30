#pragma once

#include "echo/audio/assembly_mixer.hpp"
#include "echo/audio/assembly_playback.hpp"
#include "echo/audio/offline_loudness_analyzer.hpp"
#include <algorithm>
#include <atomic>
#include <mutex>
#include <vector>

namespace echo::audio {

// The mix producer retains the selected tap until its frame reaches the device.
// Only the producer writes or analyzes samples, including the end-of-range tail.
class AssemblyLoudnessMonitor {
  public:
    explicit AssemblyLoudnessMonitor(int target) {
        request(target);
    }

    void request(int target, bool reset = false) {
        const auto index = static_cast<std::uint64_t>(target - kAssemblyLoudnessOff);
        const auto old = requested_.load(std::memory_order_relaxed);
        if (reset || old % kTargetSlots != index)
            requested_.store(
                (old / kTargetSlots + 1) * kTargetSlots + index,
                std::memory_order_release
            );
    }

    [[nodiscard]] bool changed() const {
        return applied_ != requested_.load(std::memory_order_acquire);
    }

    int configure(std::uint64_t epoch) {
        applied_ = requested_.load(std::memory_order_acquire);
        const auto target = static_cast<int>(applied_ % kTargetSlots) + kAssemblyLoudnessOff;
        if (target == kAssemblyLoudnessOff) {
            analyzer_.reset();
        } else {
            if (samples_.empty())
                samples_.resize(kCapacity * 2);
            analyzer_.emplace(48'000, 2);
        }
        epoch_ = epoch;
        begin_ = end_ = consumed_ = measured_ = published_ = 0;
        return target;
    }

    void append(std::uint64_t first, std::span<const float> samples) {
        if (!analyzer_ || samples.empty())
            return;
        if (first != end_)
            begin_ = consumed_ = first;
        const auto index = (first % kCapacity) * 2;
        const auto head = std::min<std::size_t>(samples.size(), samples_.size() - index);
        std::copy_n(samples.data(), head, samples_.data() + index);
        std::copy_n(samples.data() + head, samples.size() - head, samples_.data());
        end_ = first + samples.size() / 2;
        begin_ = std::max(begin_, end_ > kCapacity ? end_ - kCapacity : 0);
    }

    void consume(
        std::uint64_t first_played,
        std::uint64_t played_through,
        std::uint64_t end,
        bool headroom
    ) {
        if (!analyzer_ || first_played >= played_through)
            return;
        const auto next = std::max({consumed_, first_played, begin_});
        // Defer meter work when audio is running low. A bounded step keeps the
        // tap history intact if the producer is under sustained pressure.
        if (!headroom && end_ < next + kCapacity / 2)
            return;
        const auto step =
            headroom ? AssemblyMixer::block_frames : AssemblyMixer::device_block_frames;
        const auto tail = std::min({end_, played_through, next + step});
        if (next < tail) {
            const auto index = next % kCapacity;
            const auto head = std::min(tail - next, kCapacity - index);
            analyzer_->process_interleaved(samples_.data() + index * 2, head, 2);
            if (tail - next > head)
                analyzer_->process_interleaved(samples_.data(), tail - next - head, 2);
            measured_ += tail - next;
            consumed_ = tail;
        }
        const bool finished = tail == end;
        if (!headroom || measured_ == published_ || (measured_ < published_ + 4800 && !finished))
            return;
        const auto result = analyzer_->result(finished);
        {
            const std::lock_guard lock(snapshot_mutex_);
            snapshot_ = {
                measured_,
                analyzer_->short_term_lufs(),
                result.integrated_lufs,
                result.true_peak_dbtp
            };
            published_request_ = applied_;
            published_epoch_ = epoch_;
        }
        published_ = measured_;
    }

    [[nodiscard]] bool awaiting_read() const {
        return analyzer_ && consumed_ < end_;
    }

    [[nodiscard]] std::optional<AssemblyLoudnessSnapshot> snapshot(std::uint64_t epoch) const {
        const auto request = requested_.load(std::memory_order_acquire);
        const std::lock_guard lock(snapshot_mutex_);
        if (request % kTargetSlots == 0 || request != published_request_
            || epoch != published_epoch_)
            return std::nullopt;
        return snapshot_;
    }

  private:
    static constexpr std::uint64_t kTargetSlots = kMaximumAssemblyBuses + 2;
    static constexpr std::uint64_t kCapacity = 2 * AssemblyPlaybackSession::capacity_frames;
    std::atomic<std::uint64_t> requested_{0};
    std::uint64_t applied_ = 0, epoch_ = 0;
    std::uint64_t begin_ = 0, end_ = 0, consumed_ = 0, measured_ = 0, published_ = 0;
    std::vector<float> samples_;
    std::optional<OfflineLoudnessAnalyzer> analyzer_;
    mutable std::mutex snapshot_mutex_;
    AssemblyLoudnessSnapshot snapshot_;
    std::uint64_t published_request_ = 0, published_epoch_ = 0;
};

} // namespace echo::audio
