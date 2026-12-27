#include "echo/audio/low_cut_filter.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <numbers>

namespace {

float measured_rms(std::uint16_t cutoff_hertz, float tone_hertz) {
    constexpr std::uint32_t kSampleRate = 48'000;
    constexpr std::size_t kFrameCount = kSampleRate * 2;
    echo::audio::LowCutFilter filter(cutoff_hertz, kSampleRate, 1);
    double energy = 0.0;
    std::size_t measured = 0;
    for (std::size_t frame = 0; frame < kFrameCount; ++frame) {
        const float phase = static_cast<float>(
            2.0 * std::numbers::pi * static_cast<double>(tone_hertz) * static_cast<double>(frame)
            / static_cast<double>(kSampleRate)
        );
        const float output = filter.process_sample(std::sin(phase), 0);
        if (frame >= kSampleRate) {
            energy += static_cast<double>(output) * static_cast<double>(output);
            ++measured;
        }
    }
    return static_cast<float>(std::sqrt(energy / static_cast<double>(measured)));
}

float residual_after_edit() {
    constexpr std::uint32_t sample_rate = 48'000;
    constexpr std::uint32_t edit_end = 6000;
    echo::audio::LowCutFilter original(80, sample_rate, 1), edited(80, sample_rate, 1);
    float peak = 0;
    for (std::uint32_t frame = 0; frame < sample_rate; ++frame) {
        const float time = static_cast<float>(frame);
        const float dry = 0.14F * std::sin(0.011F * time) + 0.18F * std::sin(0.079F * time);
        const float wet = frame < edit_end ? 0.08F * std::sin(0.079F * time) : dry;
        const float difference = original.process_sample(dry, 0) - edited.process_sample(wet, 0);
        if (frame >= edit_end + sample_rate / 10) {
            peak = std::max(peak, std::abs(difference));
        }
    }
    return peak;
}

} // namespace

int main() {
    echo::audio::LowCutFilter bypass(0, 48'000, 2);
    if (bypass.enabled() || bypass.process_sample(0.25F, 1) != 0.25F) {
        std::fprintf(stderr, "zero cutoff must be an exact bypass\n");
        return 1;
    }

    const float below_cutoff = measured_rms(80, 20.0F);
    const float above_cutoff = measured_rms(80, 1'000.0F);
    if (!(below_cutoff < 0.05F && above_cutoff > 0.65F)) {
        std::fprintf(
            stderr,
            "unexpected low-cut response: 20 Hz=%f, 1000 Hz=%f\n",
            below_cutoff,
            above_cutoff
        );
        return 1;
    }

    const float residual = residual_after_edit();
    if (residual > 1.0e-7F) {
        std::fprintf(
            stderr,
            "low-cut roundoff persisted after rejoining dry audio: %g\n",
            static_cast<double>(residual)
        );
        return 1;
    }

    std::printf("low-cut filter test: ok\n");
    return 0;
}
