#include "echo/audio/offline_loudness_analyzer.hpp"

#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace echo::audio {
namespace {
constexpr double kLoudnessOffset = -0.691;
constexpr float kFloor = -70.0F;
constexpr std::size_t kGateHops = 4;

// ITU-R BS.1770-5 Annex 2, transposed to accumulate four phases together.
// https://www.itu.int/rec/R-REC-BS.1770-5-202311-I/en
constexpr float kTruePeakFir[][4] = {
    {0.001708984375F, -0.0291748046875F, -0.0189208984375F, -0.00830078125F},
    {0.010986328125F, 0.029296875F, 0.0330810546875F, 0.014892578125F},
    {-0.0196533203125F, -0.0517578125F, -0.0582275390625F, -0.026611328125F},
    {0.033203125F, 0.089111328125F, 0.1015625F, 0.047607421875F},
    {-0.0594482421875F, -0.16650390625F, -0.2003173828125F, -0.102294921875F},
    {0.1373291015625F, 0.465087890625F, 0.77978515625F, 0.97216796875F},
    {0.97216796875F, 0.77978515625F, 0.465087890625F, 0.1373291015625F},
    {-0.102294921875F, -0.2003173828125F, -0.16650390625F, -0.0594482421875F},
    {0.047607421875F, 0.1015625F, 0.089111328125F, 0.033203125F},
    {-0.026611328125F, -0.0582275390625F, -0.0517578125F, -0.0196533203125F},
    {0.014892578125F, 0.0330810546875F, 0.029296875F, 0.010986328125F},
    {-0.00830078125F, -0.0189208984375F, -0.0291748046875F, 0.001708984375F}
};

float loudness_from_energy(double energy) {
    return energy > 0.0
               ? std::max(kFloor, static_cast<float>(kLoudnessOffset + 10.0 * std::log10(energy)))
               : kFloor;
}

float interpolate_peak(const float* samples) {
    float phases[4]{};
    for (std::size_t tap = 0; tap < std::size(kTruePeakFir); ++tap)
        for (std::size_t phase = 0; phase < 4; ++phase)
            phases[phase] += samples[tap] * kTruePeakFir[tap][phase];
    return std::max(
        {std::abs(phases[0]), std::abs(phases[1]), std::abs(phases[2]), std::abs(phases[3])}
    );
}
} // namespace

OfflineLoudnessAnalyzer::OfflineLoudnessAnalyzer(
    std::uint32_t sample_rate,
    std::size_t channel_count
) :
    channel_count_(channel_count), weighting_(sample_rate, channel_count),
    block_step_frames_(static_cast<std::size_t>(sample_rate) / 10),
    true_peak_history_(channel_count) {
    if (channel_count_ == 0 || block_step_frames_ == 0)
        throw std::invalid_argument("program loudness analysis requires valid audio dimensions");
}

void OfflineLoudnessAnalyzer::process_interleaved(
    const float* samples,
    std::size_t frame_count,
    std::size_t channel_count
) {
    if (samples == nullptr || channel_count != channel_count_)
        throw std::invalid_argument("program loudness analysis channel layout changed");
    total_frames_ += frame_count;
    for (std::size_t frame = 0; frame < frame_count; ++frame) {
        const float* input = samples + frame * channel_count_;
        const double energy = weighting_.process_frame(input, channel_count_);
        total_energy_ += energy;
        hop_energy_ += energy;
        if (++frames_since_block_ == block_step_frames_) {
            const auto gate_front = (hop_cursor_ + kShortTermHops - kGateHops) % kShortTermHops;
            gate_energy_ += hop_energy_ - hop_history_[gate_front];
            short_term_energy_ += hop_energy_ - hop_history_[hop_cursor_];
            hop_history_[hop_cursor_] = hop_energy_;
            hop_cursor_ = (hop_cursor_ + 1) % kShortTermHops;
            if (++completed_hops_ >= kGateHops)
                block_energies_.push_back(
                    gate_energy_ / static_cast<double>(kGateHops * block_step_frames_)
                );
            frames_since_block_ = 0;
            hop_energy_ = 0.0;
        }

        const auto next = (true_peak_cursor_ + 1) % kTruePeakTaps;
        for (std::size_t channel = 0; channel < channel_count_; ++channel) {
            auto& history = true_peak_history_[channel];
            const float sample = std::isfinite(input[channel]) ? input[channel] : 0.0F;
            history[true_peak_cursor_] = history[true_peak_cursor_ + kTruePeakTaps] = sample;
            true_peak_amplitude_ = std::max(
                {true_peak_amplitude_, std::abs(sample), interpolate_peak(history.data() + next)}
            );
        }
        true_peak_cursor_ = next;
    }
}

std::optional<float> OfflineLoudnessAnalyzer::short_term_lufs() const {
    if (completed_hops_ < kShortTermHops)
        return std::nullopt;
    return loudness_from_energy(
        short_term_energy_ / static_cast<double>(kShortTermHops * block_step_frames_)
    );
}

float OfflineLoudnessAnalyzer::integrated_lufs(double amplitude) const {
    if (!(amplitude > 0.0))
        return kFloor;
    const double gain_energy = amplitude * amplitude;
    static const double absolute_gate = std::pow(10.0, (kFloor - kLoudnessOffset) / 10.0);
    const double input_gate = absolute_gate / gain_energy;
    if (block_energies_.empty())
        return total_frames_ > 0
                   ? loudness_from_energy(
                         total_energy_ / static_cast<double>(total_frames_) * gain_energy
                     )
                   : kFloor;
    double sum = 0.0;
    std::size_t count = 0;
    for (double energy : block_energies_) {
        if (energy >= input_gate) {
            sum += energy;
            ++count;
        }
    }
    if (count == 0)
        return kFloor;
    const double gate = std::max(input_gate, (sum / static_cast<double>(count)) * 0.1);
    sum = 0.0;
    count = 0;
    for (double energy : block_energies_) {
        if (energy >= gate) {
            sum += energy;
            ++count;
        }
    }
    return count > 0 ? std::min(
                           12.0F,
                           loudness_from_energy(sum / static_cast<double>(count) * gain_energy)
                       )
                     : kFloor;
}

OfflineLoudnessResult OfflineLoudnessAnalyzer::result(bool finish_true_peak) const {
    float peak = true_peak_amplitude_;
    if (finish_true_peak && total_frames_ > 0) {
        for (const auto& history : true_peak_history_) {
            std::array<float, kTruePeakTaps * 2 - 1> padded{};
            std::copy_n(history.data() + true_peak_cursor_, kTruePeakTaps, padded.data());
            for (std::size_t i = 1; i < kTruePeakTaps; ++i)
                peak = std::max(peak, interpolate_peak(padded.data() + i));
        }
    }
    return {
        .integrated_lufs = integrated_lufs(),
        .true_peak_dbtp = peak > 0 ? std::max(kFloor, 20.0F * std::log10(peak)) : kFloor
    };
}

} // namespace echo::audio
