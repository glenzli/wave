#include "echo/audio/output_limiter.hpp"

#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <limits>
#include <vector>

namespace {

void disabled_limiter_keeps_neutral_samples_and_finishes_release() {
    echo::audio::OutputLimiter limiter({}, 48'000);
    const float maximum = std::numeric_limits<float>::max();
    const float infinity = std::numeric_limits<float>::infinity();
    std::array samples{
        -0.0F,
        maximum,
        -maximum,
        1.25F,
        infinity,
        -infinity,
        std::numeric_limits<float>::quiet_NaN(),
        0.25F
    };
    limiter.process_interleaved(samples.data(), samples.size() / 2, 2);
    const std::array expected{-0.0F, maximum, -maximum, 1.25F, 0.0F, 0.0F, 0.0F, 0.25F};
    assert(samples == expected);
    assert(std::signbit(samples[0]));

    limiter.update({.enabled = true, .ceiling_centibels = 0, .release_millis = 100});
    samples.fill(2.0F);
    limiter.process_interleaved(samples.data(), samples.size() / 2, 2);
    limiter.update({});
    samples.fill(1.0F);
    limiter.process_interleaved(samples.data(), samples.size() / 2, 2);
    assert(samples.front() > 0.5F && samples.back() < 1.0F);
    assert(samples.front() < samples.back());
}

void quiet_samples_and_lookahead_keep_their_exact_semantics() {
    echo::audio::OutputLimiter limiter(
        {.enabled = true, .ceiling_centibels = 0, .release_millis = 100},
        48'000
    );
    std::array<float, 131> samples;
    samples.fill(0.75F);
    samples[0] = -0.0F;
    const auto quiet = samples;
    limiter.process_interleaved(samples.data(), samples.size(), 1);
    assert(samples == quiet);
    assert(std::signbit(samples[0]));
    assert(limiter.gain_reduction_decibels() == 0.0F);

    // The last frame of the first block needs both following samples. The
    // second sample in the next block produces an inter-sample peak over 1.0.
    samples = quiet;
    samples[62] = -0.75F;
    samples[65] = -2.0F;
    limiter.process_interleaved(samples.data(), samples.size(), 1);
    assert(samples[1] < quiet[1]);

    samples = quiet;
    limiter.process_interleaved(samples.data(), samples.size(), 1);
    assert(samples[1] < quiet[1]); // Release still advances through quiet audio.

    limiter.reset();
    samples[0] = std::numeric_limits<float>::quiet_NaN();
    samples[1] = std::numeric_limits<float>::infinity();
    limiter.process_interleaved(samples.data(), samples.size(), 1);
    assert(samples[0] == 0.0F && samples[1] == 0.0F);
}

} // namespace

int main() {
    disabled_limiter_keeps_neutral_samples_and_finishes_release();
    quiet_samples_and_lookahead_keep_their_exact_semantics();

    constexpr std::uint32_t sample_rate = 48'000;
    constexpr std::size_t channels = 2;
    std::vector<float> samples(4'800 * channels);
    for (std::size_t frame = 0; frame < samples.size() / channels; ++frame) {
        const float value = 1.4F
                            * std::sin(
                                2.0F * 3.14159265358979323846F * 997.0F * static_cast<float>(frame)
                                / static_cast<float>(sample_rate)
                            );
        samples[frame * channels] = value;
        samples[frame * channels + 1] = value * 0.8F;
    }
    echo::audio::OutputLimiter limiter(
        {.enabled = true, .ceiling_centibels = -100, .release_millis = 100},
        sample_rate
    );
    limiter.process_interleaved(samples.data(), samples.size() / channels, channels);
    const float ceiling = std::pow(10.0F, -1.0F / 20.0F);
    float peak = 0.0F;
    for (const float sample : samples) {
        peak = std::max(peak, std::abs(sample));
    }
    assert(peak <= ceiling + 1.0E-5F);
    assert(limiter.gain_reduction_decibels() > 2.0F);

    limiter.reset();
    limiter.update({});
    std::vector<float> bypass(256 * channels, 1.2F);
    limiter.process_interleaved(bypass.data(), 256, channels);
    assert(std::abs(bypass.front() - 1.2F) < 1.0E-6F);
}
