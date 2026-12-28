#pragma once

#include "echo/audio/algorithmic_reverb.hpp"
#include "echo/audio/assembly.hpp"
#include "echo/audio/delay_vfx_processor.hpp"
#include "echo/audio/dynamics_processor.hpp"
#include "echo/audio/low_cut_filter.hpp"
#include "echo/audio/parametric_equalizer.hpp"
#include <algorithm>
#include <memory>
#include <span>
#include <type_traits>

namespace echo::audio {

/// A strip runs only its enabled native processors, in authored order.
/// All preparation and processing belong to the mix producer.
class AssemblyInsertChain {
  public:
    AssemblyInsertChain(
        std::span<const AssemblyInsert> authored,
        std::uint32_t sample_rate,
        std::uint16_t channels
    ) {
        processors_.reserve(authored.size());
        for (const auto& insert : authored) {
            if (!insert.enabled)
                continue;
            std::visit(
                [&](const auto& settings) {
                    using Settings = std::decay_t<decltype(settings)>;
                    if constexpr (std::is_same_v<Settings, AssemblyHighPass>) {
                        processors_.emplace_back(
                            std::in_place_type<LowCutFilter>,
                            settings.cutoff_hertz,
                            sample_rate,
                            channels
                        );
                        warmup_millis_ = std::max<std::uint32_t>(warmup_millis_, 100);
                    } else if constexpr (std::is_same_v<Settings, ParametricEqualizerAdjustment>) {
                        processors_.emplace_back(
                            std::in_place_type<ParametricEqualizer>,
                            settings,
                            sample_rate,
                            channels
                        );
                        warmup_millis_ = std::max<std::uint32_t>(warmup_millis_, 100);
                    } else if constexpr (std::is_same_v<Settings, CompressorAdjustment>) {
                        processors_.emplace_back(
                            std::in_place_type<DynamicsProcessor>,
                            settings,
                            sample_rate
                        );
                        warmup_millis_ += 4U * settings.release_millis;
                    } else if constexpr (std::is_same_v<Settings, ReverbAdjustment>) {
                        processors_.emplace_back(
                            std::make_unique<AlgorithmicReverb>(settings, sample_rate, channels)
                        );
                        warmup_millis_ += settings.decay_millis + settings.pre_delay_millis;
                    } else if constexpr (std::is_same_v<Settings, EchoAdjustment>) {
                        processors_.emplace_back(
                            std::make_unique<DelayVfxProcessor>(
                                DelayVfxAdjustment{
                                    .character = DelayVfxCharacter::Echo,
                                    .enabled = true,
                                    .echo = settings,
                                },
                                sample_rate,
                                channels
                            )
                        );
                        warmup_millis_ +=
                            settings.delay_millis * (settings.feedback_percent ? 8U : 1U);
                    }
                },
                insert.settings
            );
        }
    }

    void process(float* samples, std::size_t frames, std::size_t channels) {
        for (auto& processor : processors_) {
            std::visit(
                [&](auto& effect) {
                    using Effect = std::decay_t<decltype(effect)>;
                    if constexpr (
                        std::is_same_v<Effect, LowCutFilter>
                        || std::is_same_v<Effect, ParametricEqualizer>
                    ) {
                        for (std::size_t frame = 0; frame < frames; ++frame) {
                            for (std::size_t channel = 0; channel < channels; ++channel) {
                                auto& sample = samples[frame * channels + channel];
                                sample = effect.process_sample(sample, channel);
                            }
                        }
                    } else if constexpr (requires {
                                             effect->process_interleaved(samples, frames, channels);
                                         }) {
                        effect->process_interleaved(samples, frames, channels);
                    } else {
                        effect.process_interleaved(samples, frames, channels);
                    }
                },
                processor
            );
        }
    }

    void reset() {
        for (auto& processor : processors_) {
            std::visit(
                [](auto& effect) {
                    if constexpr (requires { effect->reset(); })
                        effect->reset();
                    else
                        effect.reset();
                },
                processor
            );
        }
    }

    [[nodiscard]] std::uint32_t warmup_millis() const {
        return warmup_millis_;
    }

  private:
    std::vector<std::variant<
        LowCutFilter,
        ParametricEqualizer,
        DynamicsProcessor,
        std::unique_ptr<AlgorithmicReverb>,
        std::unique_ptr<DelayVfxProcessor>>>
        processors_;
    std::uint32_t warmup_millis_ = 0;
};

} // namespace echo::audio
