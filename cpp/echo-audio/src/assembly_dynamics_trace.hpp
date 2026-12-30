#pragma once

#include "echo/audio/assembly_playback.hpp"

#include <atomic>
#include <chrono>

namespace echo::audio {

// Diagnostic-only handoff. The device fills timestamps for frames it actually reads.
class AssemblyDynamicsTrace {
  public:
    static std::int64_t micros() {
        return std::chrono::duration_cast<std::chrono::microseconds>(
                   std::chrono::steady_clock::now().time_since_epoch()
        )
            .count();
    }

    void apply(
        AssemblyInsertAddress address,
        std::int64_t submitted,
        std::uint64_t frame,
        std::size_t queued
    ) {
        if (started_ < records_.size())
            records_[started_++] = {address, frame, queued, submitted, micros()};
    }

    void publish(std::uint64_t end) {
        auto ready = ready_.load(std::memory_order_relaxed);
        if (ready == started_)
            return;
        const auto now = micros();
        while (ready < started_ && records_[ready].frame < end)
            records_[ready++].ready_micros = now;
        ready_.store(ready, std::memory_order_release);
    }

    void read(std::uint64_t first, std::uint64_t last) {
        const auto ready = ready_.load(std::memory_order_acquire);
        auto read = read_.load(std::memory_order_relaxed);
        if (read == ready || records_[read].frame > last)
            return;
        const auto now = micros();
        while (read < ready && records_[read].frame <= last) {
            auto& record = records_[read++];
            if (record.frame >= first) {
                record.device_micros = now;
                record.device_frame_offset = record.frame - first;
            }
        }
        read_.store(read, std::memory_order_release);
    }

    [[nodiscard]] std::vector<AssemblyDynamicsTiming> snapshot() const {
        std::vector<AssemblyDynamicsTiming> result;
        const auto read = read_.load(std::memory_order_acquire);
        for (std::size_t i = 0; i < read; ++i)
            if (records_[i].device_micros != 0)
                result.push_back(records_[i]);
        return result;
    }

  private:
    std::array<AssemblyDynamicsTiming, 256> records_{};
    std::size_t started_ = 0;
    std::atomic<std::size_t> ready_{0}, read_{0};
};

} // namespace echo::audio
