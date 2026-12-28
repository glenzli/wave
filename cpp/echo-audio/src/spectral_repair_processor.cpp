#include "echo/audio/spectral_repair_processor.hpp"

#include "convolution/signalsmith_audiofft_adapter.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <numbers>
#include <stdexcept>
#include <vector>

namespace echo::audio {
namespace {

constexpr std::size_t kSpectrumBins = SpectralRepairProcessor::kWindowFrames / 2 + 1;
constexpr std::size_t kMaximumRegions = 64;

float feather_weight(float value, float low, float high, float feather) {
    if (value < low || value > high) {
        return 0.0F;
    }
    if (feather <= 0.0F) {
        return 1.0F;
    }
    return std::clamp(std::min((value - low) / feather, (high - value) / feather), 0.0F, 1.0F);
}

float bin_gain(
    float source_millis,
    float hertz,
    const std::vector<SpectralAttenuationRegion>& regions
) {
    float attenuation_decibels = 0.0F;
    for (const auto& region : regions) {
        if (region.attenuation_centibels == 0) {
            continue;
        }
        const float time = feather_weight(
            source_millis,
            static_cast<float>(region.start_millis),
            static_cast<float>(region.end_millis),
            static_cast<float>(region.time_feather_millis)
        );
        const float frequency = feather_weight(
            hertz,
            static_cast<float>(region.low_hertz),
            static_cast<float>(region.high_hertz),
            static_cast<float>(region.frequency_feather_hertz)
        );
        attenuation_decibels +=
            static_cast<float>(region.attenuation_centibels) / 100.0F * time * frequency;
    }
    return std::pow(10.0F, -std::min(96.0F, attenuation_decibels) / 20.0F);
}

} // namespace

void SpectralRepairProcessor::validate_regions(
    const std::vector<SpectralAttenuationRegion>& regions,
    std::uint64_t source_duration_millis,
    std::uint32_t sample_rate
) {
    if (sample_rate == 0 || regions.size() > kMaximumRegions) {
        throw std::invalid_argument("spectral repair configuration is invalid");
    }
    const auto nyquist = static_cast<std::uint32_t>(sample_rate / 2);
    for (const auto& region : regions) {
        if (region.start_millis >= region.end_millis || region.end_millis > source_duration_millis
            || region.low_hertz < 20 || region.low_hertz >= region.high_hertz
            || region.high_hertz > nyquist || region.attenuation_centibels < 0
            || region.attenuation_centibels > 9'600 || region.time_feather_millis > 250
            || region.frequency_feather_hertz > 2'000) {
            throw std::invalid_argument("spectral repair region is invalid");
        }
    }
}

void SpectralRepairProcessor::process_interleaved(
    float* samples,
    std::size_t frame_count,
    std::size_t channel_count,
    std::uint32_t sample_rate,
    std::uint64_t first_source_frame,
    const std::vector<SpectralAttenuationRegion>& regions
) {
    if (samples == nullptr || frame_count == 0 || channel_count == 0 || regions.empty()) {
        return;
    }
    if (sample_rate == 0)
        throw std::invalid_argument("spectral repair sample rate is invalid");
    const auto duration_millis = static_cast<std::uint64_t>(
        std::ceil(static_cast<double>(first_source_frame + frame_count) * 1000.0 / sample_rate)
    );
    validate_regions(regions, duration_millis, sample_rate);

    SpectralRepairStream stream(sample_rate, channel_count, regions);
    stream.push_interleaved(samples, frame_count, first_source_frame);
    stream.finish();
    if (stream.drain_interleaved(samples, nullptr, frame_count) != frame_count)
        throw std::logic_error("spectral repair did not preserve source duration");
}

SpectralRepairStream::SpectralRepairStream(
    std::uint32_t sample_rate,
    std::size_t channel_count,
    std::vector<SpectralAttenuationRegion> regions,
    std::optional<ProfiledNoiseReduction> noise_reduction
) : sample_rate_(sample_rate), channel_count_(channel_count), regions_(std::move(regions)) {
    if (sample_rate_ == 0 || channel_count_ == 0) {
        throw std::invalid_argument("spectral repair stream format is invalid");
    }
    if (noise_reduction && noise_reduction->enabled)
        noise_reducer_ = std::make_unique<ProfiledNoiseReducer>(std::move(*noise_reduction));
    window_.resize(SpectralRepairProcessor::kWindowFrames);
    for (std::size_t frame = 0; frame < window_.size(); ++frame) {
        const float phase = 2.0F * std::numbers::pi_v<float>
                            * static_cast<float>(frame) / static_cast<float>(window_.size());
        window_[frame] = 0.5F - 0.5F * std::cos(phase);
    }
    input_.resize(SpectralRepairProcessor::kWindowFrames * channel_count_);
    if (noise_reducer_)
        overlap_add_.assign(input_.size(), 0.0F);
    if (!regions_.empty())
        repair_overlap_add_.assign(input_.size(), 0.0F);
    normalization_.assign(SpectralRepairProcessor::kWindowFrames, 0.0F);
}

void SpectralRepairStream::reset() {
    if (noise_reducer_)
        noise_reducer_->reset();
    input_frames_ = 0;
    priming_frames_ = 0;
    std::fill(overlap_add_.begin(), overlap_add_.end(), 0.0F);
    std::fill(repair_overlap_add_.begin(), repair_overlap_add_.end(), 0.0F);
    std::fill(normalization_.begin(), normalization_.end(), 0.0F);
    ready_.clear();
    ready_offset_frames_ = 0;
    ready_first_source_frame_ = 0;
    next_input_source_frame_ = 0;
    next_output_source_frame_ = 0;
    received_end_source_frame_ = 0;
    started_ = false;
    finished_ = false;
}

void SpectralRepairStream::push_interleaved(
    const float* samples,
    std::size_t frame_count,
    std::uint64_t first_source_frame
) {
    if (samples == nullptr || frame_count == 0) {
        return;
    }
    if (finished_) {
        throw std::logic_error("cannot append to a finished spectral repair stream");
    }
    if (!started_) {
        started_ = true;
        // Complete the overlap history before emitting the first real sample.
        // A lone Hann edge otherwise amplifies spectral edits when normalized.
        priming_frames_ =
            SpectralRepairProcessor::kWindowFrames - SpectralRepairProcessor::kHopFrames;
        input_frames_ = priming_frames_;
        std::fill(input_.begin(), input_.end(), 0.0F);
        next_input_source_frame_ = first_source_frame;
        next_output_source_frame_ = first_source_frame;
        received_end_source_frame_ = first_source_frame;
    } else if (first_source_frame != next_input_source_frame_) {
        throw std::invalid_argument("spectral repair input is not source-contiguous");
    }
    for (std::size_t frame = 0; frame < frame_count; ++frame) {
        std::copy_n(
            samples + frame * channel_count_,
            channel_count_,
            input_.data() + input_frames_ * channel_count_
        );
        ++input_frames_;
        ++next_input_source_frame_;
        ++received_end_source_frame_;
        if (input_frames_ == SpectralRepairProcessor::kWindowFrames) {
            process_window();
            emit_hop();
        }
    }
}

void SpectralRepairStream::append_zero_frame() {
    std::fill_n(input_.data() + input_frames_ * channel_count_, channel_count_, 0.0F);
    ++input_frames_;
    ++next_input_source_frame_;
}

void SpectralRepairStream::finish() {
    if (finished_) {
        return;
    }
    finished_ = true;
    if (!started_) {
        return;
    }
    while (next_output_source_frame_ < received_end_source_frame_) {
        while (input_frames_ < SpectralRepairProcessor::kWindowFrames) {
            append_zero_frame();
        }
        process_window();
        emit_hop();
    }
}

void SpectralRepairStream::process_window() {
    const float source_millis =
        static_cast<float>(
            static_cast<double>(next_output_source_frame_)
            + SpectralRepairProcessor::kWindowFrames / 2 - static_cast<double>(priming_frames_)
        )
        * 1000.0F / static_cast<float>(sample_rate_);
    const bool repair_window =
        std::any_of(regions_.begin(), regions_.end(), [&](const auto& region) {
            return region.attenuation_centibels != 0
                   && source_millis >= static_cast<float>(region.start_millis)
                   && source_millis <= static_cast<float>(region.end_millis);
        });
    for (std::size_t index = 0; index < window_.size(); ++index)
        normalization_[index] += window_[index] * window_[index];
    // The unchanged source does not need an FFT round trip. Reconstruct only
    // the spectral correction unless a learned noise profile also runs globally.
    if (!repair_window && !noise_reducer_)
        return;

    audiofft::AudioFFT fft;
    fft.init(SpectralRepairProcessor::kWindowFrames);
    std::vector<float> frame(SpectralRepairProcessor::kWindowFrames);
    std::vector<float> real(kSpectrumBins * channel_count_);
    std::vector<float> imaginary(kSpectrumBins * channel_count_);
    std::vector<float> powers(noise_reducer_ ? kSpectrumBins : 0, 0);
    constexpr float scale = 4.0F / static_cast<float>(SpectralRepairProcessor::kWindowFrames);
    for (std::size_t channel = 0; channel < channel_count_; ++channel) {
        for (std::size_t index = 0; index < frame.size(); ++index)
            frame[index] = input_[index * channel_count_ + channel] * window_[index];
        auto* re = real.data() + channel * kSpectrumBins;
        auto* im = imaginary.data() + channel * kSpectrumBins;
        fft.fft(frame.data(), re, im);
        for (std::size_t bin = 0; bin < powers.size(); ++bin)
            powers[bin] =
                std::max(powers[bin], (re[bin] * re[bin] + im[bin] * im[bin]) * scale * scale);
    }
    const auto noise_gains = noise_reducer_ ? noise_reducer_->gains(powers) : std::vector<float>{};
    for (std::size_t channel = 0; channel < channel_count_; ++channel) {
        auto* re = real.data() + channel * kSpectrumBins;
        auto* im = imaginary.data() + channel * kSpectrumBins;
        const auto add_window = [&](std::vector<float>& output) {
            fft.ifft(frame.data(), re, im);
            for (std::size_t index = 0; index < frame.size(); ++index)
                output[index * channel_count_ + channel] += frame[index] * window_[index];
        };
        if (noise_reducer_) {
            for (std::size_t bin = 0; bin < noise_gains.size(); ++bin) {
                re[bin] *= noise_gains[bin];
                im[bin] *= noise_gains[bin];
            }
            add_window(overlap_add_);
        }
        if (repair_window) {
            for (std::size_t bin = 0; bin < kSpectrumBins; ++bin) {
                const float frequency =
                    static_cast<float>(bin) * static_cast<float>(sample_rate_)
                    / static_cast<float>(SpectralRepairProcessor::kWindowFrames);
                const float correction = bin_gain(source_millis, frequency, regions_) - 1.0F;
                re[bin] *= correction;
                im[bin] *= correction;
            }
            add_window(repair_overlap_add_);
        }
    }
}

void SpectralRepairStream::emit_hop() {
    if (ready_.empty()) {
        ready_first_source_frame_ = next_output_source_frame_;
    }
    const std::size_t emitted_frames =
        priming_frames_ > 0 ? 0
        : finished_         ? static_cast<std::size_t>(std::min<std::uint64_t>(
                                  SpectralRepairProcessor::kHopFrames,
                                  received_end_source_frame_ - next_output_source_frame_
                              ))
                            : SpectralRepairProcessor::kHopFrames;
    const std::size_t ready_frames = ready_.size() / channel_count_;
    ready_.resize((ready_frames + emitted_frames) * channel_count_);
    std::array<float, SpectralRepairProcessor::kHopFrames> repair_mix{};
    const auto source_frame = [this](std::uint64_t millis) {
        return (millis * sample_rate_ + 999) / 1000;
    };
    const auto first = next_output_source_frame_;
    for (const auto& region : regions_) {
        if (region.attenuation_centibels == 0)
            continue;
        const auto start = source_frame(region.start_millis);
        const auto end = source_frame(region.end_millis);
        const auto ramp = std::max<std::uint64_t>(
            1,
            std::min<std::uint64_t>(SpectralRepairProcessor::kHopFrames, (end - start) / 2)
        );
        for (auto frame = std::max(first, start); frame < std::min(first + emitted_frames, end);
             ++frame) {
            const auto distance = std::min(frame - start, end - 1 - frame);
            const float t = static_cast<float>(std::min(distance, ramp)) / static_cast<float>(ramp);
            // Taper the STFT contribution inside the selected interval to keep its edges
            // continuous.
            auto& weight = repair_mix[frame - first];
            weight = std::max(weight, t * t * (3.0F - 2.0F * t));
        }
    }
    for (std::size_t frame = 0; frame < emitted_frames; ++frame) {
        const float divisor = normalization_[frame];
        for (std::size_t channel = 0; channel < channel_count_; ++channel) {
            const auto index = frame * channel_count_ + channel;
            float value =
                noise_reducer_ && divisor > 1.0E-6F ? overlap_add_[index] / divisor : input_[index];
            if (repair_mix[frame] > 0 && divisor > 1.0E-6F)
                value += repair_overlap_add_[index] / divisor * repair_mix[frame];
            ready_[ready_frames * channel_count_ + index] = value;
        }
    }
    const std::size_t hop_samples = SpectralRepairProcessor::kHopFrames * channel_count_;
    std::move(
        input_.begin() + static_cast<std::ptrdiff_t>(hop_samples),
        input_.end(),
        input_.begin()
    );
    const auto advance_overlap = [hop_samples](std::vector<float>& overlap) {
        if (overlap.empty())
            return;
        const auto hop = static_cast<std::ptrdiff_t>(hop_samples);
        std::move(overlap.begin() + hop, overlap.end(), overlap.begin());
        std::fill(overlap.end() - hop, overlap.end(), 0.0F);
    };
    advance_overlap(overlap_add_);
    advance_overlap(repair_overlap_add_);
    std::move(
        normalization_.begin() + static_cast<std::ptrdiff_t>(SpectralRepairProcessor::kHopFrames),
        normalization_.end(),
        normalization_.begin()
    );
    std::fill(
        normalization_.end() - static_cast<std::ptrdiff_t>(SpectralRepairProcessor::kHopFrames),
        normalization_.end(),
        0.0F
    );
    input_frames_ -= SpectralRepairProcessor::kHopFrames;
    if (priming_frames_ > 0)
        priming_frames_ -= SpectralRepairProcessor::kHopFrames;
    else
        next_output_source_frame_ += emitted_frames;
}

std::size_t SpectralRepairStream::drain_interleaved(
    float* output,
    std::uint64_t* source_frames,
    std::size_t capacity_frames
) {
    const std::size_t ready_frames = ready_.size() / channel_count_ - ready_offset_frames_;
    const std::size_t count = std::min(ready_frames, capacity_frames);
    if (count == 0 || output == nullptr) {
        return 0;
    }
    std::copy_n(
        ready_.data() + ready_offset_frames_ * channel_count_,
        count * channel_count_,
        output
    );
    if (source_frames != nullptr) {
        for (std::size_t frame = 0; frame < count; ++frame) {
            source_frames[frame] = ready_first_source_frame_ + ready_offset_frames_ + frame;
        }
    }
    ready_offset_frames_ += count;
    if (ready_offset_frames_ == ready_.size() / channel_count_) {
        ready_.clear();
        ready_offset_frames_ = 0;
    }
    return count;
}

} // namespace echo::audio
