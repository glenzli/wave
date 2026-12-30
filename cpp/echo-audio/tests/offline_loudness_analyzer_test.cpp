#include "echo/audio/offline_loudness_analyzer.hpp"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <numbers>
#include <vector>

int main() {
    constexpr std::uint32_t sample_rate = 48'000;
    constexpr std::size_t channels = 2;
    std::vector<float> tone(sample_rate * 2 * channels);
    for (std::size_t frame = 0; frame < tone.size() / channels; ++frame) {
        const float sample = 0.1F
                             * std::sin(
                                 2.0F * 3.14159265358979323846F * 1'000.0F
                                 * static_cast<float>(frame) / static_cast<float>(sample_rate)
                             );
        tone[frame * channels] = sample;
        tone[frame * channels + 1] = sample;
    }
    echo::audio::OfflineLoudnessAnalyzer analyzer(sample_rate, channels);
    analyzer.process_interleaved(tone.data(), tone.size() / channels, channels);
    const echo::audio::OfflineLoudnessResult result = analyzer.result();
    assert(result.integrated_lufs > -21.0F && result.integrated_lufs < -19.0F);
    assert(result.true_peak_dbtp > -20.1F && result.true_peak_dbtp < -19.8F);
    assert(!analyzer.short_term_lufs());
    assert(std::abs(analyzer.integrated_lufs(0.5) - result.integrated_lufs + 6.0206F) < 0.001F);
    analyzer.process_interleaved(tone.data(), sample_rate, channels);
    const auto loud_short_term = analyzer.short_term_lufs();
    assert(loud_short_term && std::abs(*loud_short_term - result.integrated_lufs) < 0.02F);
    for (float& sample : tone)
        sample *= 0.2F;
    analyzer.process_interleaved(tone.data(), tone.size() / channels, channels);
    analyzer.process_interleaved(tone.data(), sample_rate, channels);
    assert(std::abs(*analyzer.short_term_lufs() - *loud_short_term + 13.9794F) < 0.02F);

    // A quarter-rate sine with peaks between samples. The taper excludes edge transients.
    std::vector<float> intersample(sample_rate);
    for (std::size_t frame = 0; frame < intersample.size(); ++frame) {
        const auto edge = std::min(frame, intersample.size() - 1 - frame);
        const double fade = std::min(1.0, static_cast<double>(edge) / 1024.0);
        intersample[frame] = static_cast<float>(
            fade * std::sin(std::numbers::pi / 4 + (frame % 4) * std::numbers::pi / 2)
        );
    }
    echo::audio::OfflineLoudnessAnalyzer peak(sample_rate, 1);
    for (std::size_t offset = 0; offset < intersample.size();) {
        const auto count = std::min<std::size_t>(373, intersample.size() - offset);
        peak.process_interleaved(intersample.data() + offset, count, 1);
        offset += count;
    }
    assert(std::abs(peak.result().true_peak_dbtp) < 0.25F);

    std::vector<float> silence(sample_rate * channels, 0.0F);
    echo::audio::OfflineLoudnessAnalyzer silent(sample_rate, channels);
    silent.process_interleaved(silence.data(), silence.size() / channels, channels);
    assert(silent.result().integrated_lufs == -70.0F);
}
