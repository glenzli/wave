#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>

#include "echo/audio/playback.hpp"

namespace echo::audio {

// Bounded, append-only diagnostics for a live gain gesture. The producer
// publishes the source frame, then the device reader completes the record.
class SourceGainTrace {
  public:
    void start_ramp(float amplitude, std::uint64_t source_frame, std::size_t queued_frames) {
        if (started_ == events_.size())
            return;
        events_[started_++] = {
            .gain_amplitude = amplitude,
            .source_frame = source_frame,
            .processing_micros = micros(),
            .queued_frames = queued_frames,
        };
    }

    void publish(std::uint64_t last_source_frame) {
        auto position = ready_.load(std::memory_order_relaxed);
        if (position == started_)
            return;
        const auto now = micros();
        while (position < started_ && events_[position].source_frame <= last_source_frame) {
            events_[position++].ready_micros = now;
        }
        ready_.store(position, std::memory_order_release);
    }

    void device_read(
        const float* samples,
        std::size_t frames,
        std::size_t channels,
        std::uint64_t first_source_frame,
        std::uint64_t last_source_frame
    ) {
        if (frames == 0)
            return;
        const auto ready = ready_.load(std::memory_order_acquire);
        auto position = heard_.load(std::memory_order_relaxed);
        if (position < ready && events_[position].source_frame >= first_source_frame
            && events_[position].source_frame <= last_source_frame) {
            const auto now = micros();
            while (position < ready && events_[position].source_frame <= last_source_frame) {
                auto& event = events_[position++];
                event.device_read_micros = now;
                event.device_frame_offset = event.source_frame - first_source_frame;
            }
            heard_.store(position, std::memory_order_release);
        }
        auto peak = peak_.load(std::memory_order_relaxed);
        auto step = max_sample_step_.load(std::memory_order_relaxed);
        auto nonfinite = nonfinite_samples_.load(std::memory_order_relaxed);
        for (std::size_t frame = 0; frame < frames; ++frame) {
            for (std::size_t channel = 0; channel < channels; ++channel) {
                const auto sample = samples[frame * channels + channel];
                if (!std::isfinite(sample)) {
                    ++nonfinite;
                    continue;
                }
                peak = std::max(peak, std::abs(sample));
                if (has_previous_)
                    step = std::max(step, std::abs(sample - previous_[channel]));
                previous_[channel] = sample;
            }
            has_previous_ = true;
        }
        peak_.store(peak, std::memory_order_relaxed);
        max_sample_step_.store(step, std::memory_order_relaxed);
        nonfinite_samples_.store(nonfinite, std::memory_order_relaxed);
    }

    [[nodiscard]] SourceGainObservation snapshot() const {
        const auto heard = heard_.load(std::memory_order_acquire);
        return {
            .changes = {events_.data(), events_.data() + heard},
            .peak = peak_.load(std::memory_order_relaxed),
            .max_sample_step = max_sample_step_.load(std::memory_order_relaxed),
            .nonfinite_samples = nonfinite_samples_.load(std::memory_order_relaxed),
        };
    }

  private:
    static std::int64_t micros() {
        return std::chrono::duration_cast<std::chrono::microseconds>(
                   std::chrono::steady_clock::now().time_since_epoch()
        )
            .count();
    }

    std::array<SourceGainTiming, 64> events_{};
    std::size_t started_ = 0;
    std::atomic<std::size_t> ready_{0};
    std::atomic<std::size_t> heard_{0};
    std::atomic<float> peak_{0.0F};
    std::atomic<float> max_sample_step_{0.0F};
    std::atomic<std::size_t> nonfinite_samples_{0};
    std::array<float, 2> previous_{};
    bool has_previous_ = false;
};

} // namespace echo::audio
