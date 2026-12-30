#include "assembly_dynamics.hpp"

#include <algorithm>
#include <cmath>
#include <numbers>
#include <stdexcept>
#include <utility>

namespace echo::audio {
namespace {
constexpr double kHalfKneeDb = 3.0;

double smoothing_step(std::uint32_t rate, double millis) {
    return -std::expm1(-1000.0 / (static_cast<double>(rate) * millis));
}

bool valid_envelope(std::int16_t threshold, std::uint16_t attack, std::uint16_t release) {
    return threshold >= -6000 && threshold <= 0 && attack >= 1 && attack <= 200 && release >= 20
           && release <= 2000;
}
} // namespace

bool valid_assembly_dynamics(const AssemblyDynamicEq& settings, std::uint32_t sample_rate) {
    return settings.frequency_hertz >= 40 && settings.frequency_hertz <= 16'000
           && settings.frequency_hertz < sample_rate / 2 && settings.q_hundredths >= 40
           && settings.q_hundredths <= 800 && std::abs(settings.range_centibels) <= 1200
           && valid_envelope(
               settings.threshold_centibels,
               settings.attack_millis,
               settings.release_millis
           );
}

bool valid_assembly_dynamics(const AssemblySidechainCompressor& settings) {
    return settings.ratio_tenths >= 10 && settings.ratio_tenths <= 200
           && settings.reduction_centibels <= 1800 && settings.hold_millis <= 500
           && valid_envelope(
               settings.threshold_centibels,
               settings.attack_millis,
               settings.release_millis
           );
}

AssemblyDynamicsEnvelope::AssemblyDynamicsEnvelope(
    std::uint32_t sample_rate,
    std::int16_t threshold_centibels,
    double slope,
    double range_db,
    std::uint16_t attack_millis,
    std::uint16_t hold_millis,
    std::uint16_t release_millis
) :
    sample_rate_(sample_rate), detector_step_(smoothing_step(sample_rate, 18)),
    control_step_(smoothing_step(sample_rate, 12)) {
    if (sample_rate == 0 || !valid_envelope(threshold_centibels, attack_millis, release_millis)
        || hold_millis > 500)
        throw std::invalid_argument("assembly dynamics parameters are outside the supported range");
    update(threshold_centibels, slope, range_db, attack_millis, hold_millis, release_millis);
}

void AssemblyDynamicsEnvelope::update(
    std::int16_t threshold_centibels,
    double slope,
    double range_db,
    std::uint16_t attack_millis,
    std::uint16_t hold_millis,
    std::uint16_t release_millis
) {
    threshold_db_ = threshold_centibels / 100.0;
    knee_power_ = std::pow(10.0, (threshold_db_ - kHalfKneeDb) / 10.0);
    slope_ = slope;
    range_db_ = range_db;
    attack_step_ = smoothing_step(sample_rate_, attack_millis);
    release_step_ = smoothing_step(sample_rate_, release_millis);
    hold_frames_ = hold_millis * sample_rate_ / 1000U;
    hold_remaining_ = std::min(hold_remaining_, hold_frames_);
    const double limit = std::pow(10.0, range_db_ / 20.0);
    min_gain_ = std::min(1.0, limit);
    max_gain_ = std::max(1.0, limit);
}

double AssemblyDynamicsEnvelope::advance(double power) {
    power_ += (power - power_) * detector_step_;
    if (power_ < 1.0e-24)
        power_ = 0.0;
    double target = 1.0;
    if (power_ > knee_power_) {
        const double over = 10.0 * std::log10(power_) - threshold_db_;
        const double inside = over + kHalfKneeDb;
        const double knee = over >= kHalfKneeDb ? over : inside * inside / (4.0 * kHalfKneeDb);
        const double amount = std::min(std::abs(range_db_), slope_ * knee);
        target = std::pow(10.0, std::copysign(amount, range_db_) / 20.0);
    }

    if (gain_ < min_gain_ || gain_ > max_gain_) {
        // Shrinking or reversing the range should respond without a full hold/release or a step.
        hold_remaining_ = 0;
        gain_ += (target - gain_) * control_step_;
    } else if (std::abs(target - 1.0) > std::abs(gain_ - 1.0)) {
        hold_remaining_ = hold_frames_;
        gain_ += (target - gain_) * attack_step_;
    } else if (hold_remaining_ != 0) {
        --hold_remaining_;
    } else {
        gain_ += (target - gain_) * release_step_;
    }
    if (hold_remaining_ == 0 && target == 1.0 && std::abs(gain_ - 1.0) < 1.0e-8)
        gain_ = 1.0;
    return gain_;
}

float AssemblyDynamicsEnvelope::gain_db() const {
    return static_cast<float>(20.0 * std::log10(gain_));
}

void AssemblyDynamicsEnvelope::reset() {
    hold_remaining_ = 0;
    power_ = 0.0;
    gain_ = 1.0;
}

AssemblyDynamicEqProcessor::AssemblyDynamicEqProcessor(
    AssemblyDynamicEq settings,
    std::uint32_t sample_rate
) :
    sample_rate_(sample_rate), retune_frames_(std::max(1U, sample_rate / 100)), settings_(settings),
    envelope_(
        sample_rate,
        settings.threshold_centibels,
        0.5,
        settings.range_centibels / 100.0,
        settings.attack_millis,
        0,
        settings.release_millis
    ),
    band_(make_band(settings)), previous_band_(band_) {
    if (!valid_assembly_dynamics(settings, sample_rate))
        throw std::invalid_argument("dynamic EQ band is outside the supported range");
}

AssemblyDynamicEqProcessor::Band
AssemblyDynamicEqProcessor::make_band(const AssemblyDynamicEq& settings) const {
    const double omega = 2.0 * std::numbers::pi * settings.frequency_hertz / sample_rate_;
    const double alpha = std::sin(omega) / (2.0 * (settings.q_hundredths / 100.0));
    const double inverse_a0 = 1.0 / (1.0 + alpha);
    return {
        .b0 = alpha * inverse_a0,
        .a1 = -2.0 * std::cos(omega) * inverse_a0,
        .a2 = (1.0 - alpha) * inverse_a0
    };
}

void AssemblyDynamicEqProcessor::begin_retune(Band band) {
    previous_band_ = band_;
    band_ = band;
    retune_remaining_ = retune_frames_;
}

bool AssemblyDynamicEqProcessor::update(AssemblyDynamicEq settings) {
    if (!valid_assembly_dynamics(settings, sample_rate_))
        return false;
    if (settings == settings_)
        return true;
    if (settings.frequency_hertz != settings_.frequency_hertz
        || settings.q_hundredths != settings_.q_hundredths) {
        auto band = make_band(settings);
        if (retune_remaining_ == 0)
            begin_retune(band);
        else
            pending_band_ = band;
    }
    settings_ = settings;
    envelope_.update(
        settings.threshold_centibels,
        0.5,
        settings.range_centibels / 100.0,
        settings.attack_millis,
        0,
        settings.release_millis
    );
    return true;
}

double AssemblyDynamicEqProcessor::Band::sample(double input, std::size_t channel) {
    auto& memory = state[channel];
    const double filtered = b0 * input + memory.z1;
    const auto avoid_subnormal = [](double value) {
        return std::abs(value) < 1.0e-24 ? 0.0 : value;
    };
    memory.z1 = avoid_subnormal(memory.z2 - a1 * filtered);
    memory.z2 = avoid_subnormal(-b0 * input - a2 * filtered);
    return filtered;
}

void AssemblyDynamicEqProcessor::process_interleaved(float* stereo, std::size_t frames) {
    for (std::size_t frame = 0; frame < frames; ++frame) {
        float& left = stereo[frame * 2];
        float& right = stereo[frame * 2 + 1];
        double left_band = band_.sample(left, 0);
        double right_band = band_.sample(right, 1);
        if (retune_remaining_ != 0) {
            const double weight =
                static_cast<double>(retune_frames_ - retune_remaining_) / retune_frames_;
            left_band = std::lerp(previous_band_.sample(left, 0), left_band, weight);
            right_band = std::lerp(previous_band_.sample(right, 1), right_band, weight);
            if (--retune_remaining_ == 0) {
                if (auto pending = std::exchange(pending_band_, std::nullopt))
                    begin_retune(*pending);
            }
        }
        const double gain =
            envelope_.advance(std::max(left_band * left_band, right_band * right_band));
        if (gain != 1.0) {
            left = static_cast<float>(left + left_band * (gain - 1.0));
            right = static_cast<float>(right + right_band * (gain - 1.0));
        }
    }
}

void AssemblyDynamicEqProcessor::reset() {
    envelope_.reset();
    band_ = make_band(settings_);
    pending_band_.reset();
    retune_remaining_ = 0;
}

AssemblySidechainProcessor::AssemblySidechainProcessor(
    AssemblySidechainCompressor settings,
    std::uint32_t sample_rate
) :
    key_track_index_(settings.key_track_index.value()), settings_(settings),
    envelope_(
        sample_rate,
        settings.threshold_centibels,
        1.0 - 10.0 / settings.ratio_tenths,
        -settings.reduction_centibels / 100.0,
        settings.attack_millis,
        settings.hold_millis,
        settings.release_millis
    ) {
    if (!valid_assembly_dynamics(settings))
        throw std::invalid_argument(
            "sidechain compression parameters are outside the supported range"
        );
}

bool AssemblySidechainProcessor::update(AssemblySidechainCompressor settings) {
    if (!valid_assembly_dynamics(settings) || settings.key_track_index != key_track_index_)
        return false;
    if (settings == settings_)
        return true;
    settings_ = settings;
    envelope_.update(
        settings.threshold_centibels,
        1.0 - 10.0 / settings.ratio_tenths,
        -settings.reduction_centibels / 100.0,
        settings.attack_millis,
        settings.hold_millis,
        settings.release_millis
    );
    return true;
}

void AssemblySidechainProcessor::process_interleaved(
    float* stereo,
    std::span<const float> key_power
) {
    for (std::size_t frame = 0; frame < key_power.size(); ++frame) {
        const auto gain = static_cast<float>(envelope_.advance(key_power[frame]));
        stereo[frame * 2] *= gain;
        stereo[frame * 2 + 1] *= gain;
    }
}

void AssemblySidechainProcessor::reset() {
    envelope_.reset();
}

} // namespace echo::audio
