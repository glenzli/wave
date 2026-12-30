#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <vector>

#include "echo/audio/k_weighting_filter.hpp"

namespace echo::audio {

struct OfflineLoudnessResult {
    float integrated_lufs = -70.0F;
    float true_peak_dbtp = -70.0F;
};

/// Program analysis shared by playback's meter producer and offline delivery.
/// Measurements use 100 ms hops, BS.1770 gating and four-phase true peak.
class OfflineLoudnessAnalyzer {
  public:
    OfflineLoudnessAnalyzer(std::uint32_t sample_rate, std::size_t channel_count);

    void
    process_interleaved(const float* samples, std::size_t frame_count, std::size_t channel_count);
    [[nodiscard]] OfflineLoudnessResult result(bool finish_true_peak = true) const;
    [[nodiscard]] std::optional<float> short_term_lufs() const;
    [[nodiscard]] float integrated_lufs(double amplitude = 1.0) const;

  private:
    static constexpr std::size_t kTruePeakTaps = 12;
    static constexpr std::size_t kShortTermHops = 30;

    std::size_t channel_count_ = 0;
    KWeightingFilter weighting_;
    std::array<double, kShortTermHops> hop_history_{};
    std::size_t hop_cursor_ = 0;
    std::size_t completed_hops_ = 0;
    double hop_energy_ = 0.0;
    double gate_energy_ = 0.0;
    double short_term_energy_ = 0.0;
    double total_energy_ = 0.0;
    std::uint64_t total_frames_ = 0;
    std::size_t frames_since_block_ = 0;
    std::size_t block_step_frames_ = 0;
    std::vector<double> block_energies_;
    std::vector<std::array<float, 2 * kTruePeakTaps>> true_peak_history_;
    std::size_t true_peak_cursor_ = 0;
    float true_peak_amplitude_ = 0.0F;
};

} // namespace echo::audio
