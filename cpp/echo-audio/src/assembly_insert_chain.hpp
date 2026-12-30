#pragma once

#include "assembly_dynamics.hpp"
#include "echo/audio/algorithmic_reverb.hpp"
#include "echo/audio/assembly.hpp"
#include "echo/audio/de_esser.hpp"
#include "echo/audio/delay_vfx_processor.hpp"
#include "echo/audio/dynamics_processor.hpp"
#include "echo/audio/low_cut_filter.hpp"
#include "echo/audio/parametric_equalizer.hpp"
#include <algorithm>
#include <memory>
#include <span>
#include <stdexcept>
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
        dynamics_slots_.fill(kMaximumAssemblyInserts);
        processors_.reserve(authored.size());
        for (std::size_t slot = 0; slot < authored.size(); ++slot) {
            const auto& insert = authored[slot];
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
                    } else if constexpr (std::is_same_v<Settings, AssemblyLowPass>) {
                        processors_.emplace_back(
                            std::in_place_type<ButterworthFilter>,
                            settings.cutoff_hertz,
                            sample_rate,
                            channels,
                            ButterworthFilter::Pass::Low
                        );
                        warmup_millis_ = std::max<std::uint32_t>(warmup_millis_, 250);
                    } else if constexpr (std::is_same_v<Settings, ParametricEqualizerAdjustment>) {
                        processors_.emplace_back(
                            std::in_place_type<ParametricEqualizer>,
                            settings,
                            sample_rate,
                            channels
                        );
                        warmup_millis_ = std::max<std::uint32_t>(warmup_millis_, 100);
                    } else if constexpr (std::is_same_v<Settings, AssemblyDynamicEq>) {
                        dynamics_slots_[slot] = processors_.size();
                        processors_.emplace_back(
                            std::in_place_type<AssemblyDynamicEqProcessor>,
                            settings,
                            sample_rate
                        );
                        warmup_millis_ += std::get<AssemblyDynamicEqProcessor>(processors_.back())
                                              .warmup_millis();
                    } else if constexpr (std::is_same_v<Settings, CompressorAdjustment>) {
                        processors_.emplace_back(
                            std::in_place_type<DynamicsProcessor>,
                            settings,
                            sample_rate
                        );
                        warmup_millis_ += 4U * settings.release_millis;
                    } else if constexpr (std::is_same_v<Settings, AssemblySidechainCompressor>) {
                        if (!settings.key_track_index)
                            return;
                        dynamics_slots_[slot] = processors_.size();
                        processors_.emplace_back(
                            std::in_place_type<AssemblySidechainProcessor>,
                            settings,
                            sample_rate
                        );
                        warmup_millis_ += std::get<AssemblySidechainProcessor>(processors_.back())
                                              .warmup_millis();
                    } else if constexpr (std::is_same_v<Settings, DeEsserAdjustment>) {
                        if (!settings.enabled || settings.reduction_centibels == 0)
                            return;
                        processors_.emplace_back(
                            std::in_place_type<DeEsser>,
                            settings,
                            sample_rate,
                            channels
                        );
                        warmup_millis_ +=
                            1'800; // Settle the linked detector and release envelopes.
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

    void process(
        float* samples,
        std::size_t frames,
        std::size_t channels,
        std::span<const std::span<const float>> key_power
    ) {
        for (auto& processor : processors_) {
            std::visit(
                [&](auto& effect) {
                    using Effect = std::decay_t<decltype(effect)>;
                    if constexpr (
                        std::is_same_v<Effect, ButterworthFilter>
                        || std::is_same_v<Effect, ParametricEqualizer>
                    ) {
                        for (std::size_t frame = 0; frame < frames; ++frame) {
                            for (std::size_t channel = 0; channel < channels; ++channel) {
                                auto& sample = samples[frame * channels + channel];
                                sample = effect.process_sample(sample, channel);
                            }
                        }
                    } else if constexpr (std::is_same_v<Effect, AssemblyDynamicEqProcessor>) {
                        effect.process_interleaved(samples, frames);
                    } else if constexpr (std::is_same_v<Effect, AssemblySidechainProcessor>) {
                        effect.process_interleaved(samples, key_power[effect.key_track_index()]);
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

    [[nodiscard]] bool has_dynamics() const {
        return std::ranges::any_of(dynamics_slots_, [](auto slot) {
            return slot != kMaximumAssemblyInserts;
        });
    }

    bool update_dynamics(std::size_t slot, const AssemblyDynamicsSettings& settings) {
        const auto index = dynamics_slots_[slot];
        if (index == kMaximumAssemblyInserts)
            return false;
        return std::visit(
            [&](const auto& value) {
                using Processor = std::conditional_t<
                    std::is_same_v<std::decay_t<decltype(value)>, AssemblyDynamicEq>,
                    AssemblyDynamicEqProcessor,
                    AssemblySidechainProcessor>;
                auto* processor = std::get_if<Processor>(&processors_[index]);
                if (!processor)
                    return false;
                const auto before = processor->warmup_millis();
                if (!processor->update(value))
                    return false;
                warmup_millis_ = warmup_millis_ - before + processor->warmup_millis();
                return true;
            },
            settings
        );
    }

    [[nodiscard]] AssemblyInsertGains dynamics_gains() const {
        AssemblyInsertGains values{};
        for (std::size_t slot = 0; slot < dynamics_slots_.size(); ++slot) {
            const auto index = dynamics_slots_[slot];
            if (index == kMaximumAssemblyInserts)
                continue;
            values[slot] = std::visit(
                [](const auto& effect) {
                    if constexpr (requires { effect.gain_db(); })
                        return effect.gain_db();
                    return 0.0F;
                },
                processors_[index]
            );
        }
        return values;
    }

    void mark_sidechain_keys(std::span<bool> keys) const {
        for (const auto& processor : processors_) {
            if (const auto* sidechain = std::get_if<AssemblySidechainProcessor>(&processor)) {
                const auto index = sidechain->key_track_index();
                if (index >= keys.size())
                    throw std::invalid_argument("sidechain key track is outside the mixer");
                keys[index] = true;
            }
        }
    }

  private:
    std::vector<std::variant<
        ButterworthFilter,
        ParametricEqualizer,
        AssemblyDynamicEqProcessor,
        DynamicsProcessor,
        AssemblySidechainProcessor,
        DeEsser,
        std::unique_ptr<AlgorithmicReverb>,
        std::unique_ptr<DelayVfxProcessor>>>
        processors_;
    std::array<std::size_t, kMaximumAssemblyInserts> dynamics_slots_;
    std::uint32_t warmup_millis_ = 0;
};

} // namespace echo::audio
