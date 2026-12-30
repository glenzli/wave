#pragma once

#include "echo/audio/assembly.hpp"

#include <span>

namespace echo::audio {

/// One linked RMS detector with a soft knee and bounded gain movement.
class AssemblyDynamicsEnvelope {
  public:
    AssemblyDynamicsEnvelope(
        std::uint32_t sample_rate,
        std::int16_t threshold_centibels,
        double slope,
        double range_db,
        std::uint16_t attack_millis,
        std::uint16_t hold_millis,
        std::uint16_t release_millis
    );
    void update(
        std::int16_t threshold_centibels,
        double slope,
        double range_db,
        std::uint16_t attack_millis,
        std::uint16_t hold_millis,
        std::uint16_t release_millis
    );
    [[nodiscard]] double advance(double power);
    [[nodiscard]] float gain_db() const;
    void reset();

  private:
    const std::uint32_t sample_rate_;
    const double detector_step_;
    const double control_step_;
    double threshold_db_;
    double knee_power_;
    double slope_;
    double range_db_;
    double attack_step_;
    double release_step_;
    double min_gain_;
    double max_gain_;
    std::uint32_t hold_frames_;
    std::uint32_t hold_remaining_ = 0;
    double power_ = 0.0;
    double gain_ = 1.0;
};

/// A proportional cut or boost of one bell band, driven by that band's level.
class AssemblyDynamicEqProcessor {
  public:
    AssemblyDynamicEqProcessor(AssemblyDynamicEq settings, std::uint32_t sample_rate);
    bool update(AssemblyDynamicEq settings);
    void process_interleaved(float* stereo, std::size_t frames);
    void reset();
    [[nodiscard]] float gain_db() const {
        return envelope_.gain_db();
    }
    [[nodiscard]] std::uint32_t warmup_millis() const {
        return 6U * settings_.release_millis + 500;
    }

  private:
    struct BandState {
        double z1 = 0.0;
        double z2 = 0.0;
    };
    struct Band {
        std::array<BandState, 2> state{};
        double b0;
        double a1;
        double a2;
        [[nodiscard]] double sample(double input, std::size_t channel);
    };
    [[nodiscard]] Band make_band(const AssemblyDynamicEq& settings) const;
    void begin_retune(Band band);

    const std::uint32_t sample_rate_;
    const std::uint32_t retune_frames_;
    AssemblyDynamicEq settings_;
    AssemblyDynamicsEnvelope envelope_;
    Band band_;
    Band previous_band_;
    std::optional<Band> pending_band_;
    std::uint32_t retune_remaining_ = 0;
};

/// The key is a synchronized power signal from an explicitly selected track.
class AssemblySidechainProcessor {
  public:
    AssemblySidechainProcessor(AssemblySidechainCompressor settings, std::uint32_t sample_rate);
    bool update(AssemblySidechainCompressor settings);
    void process_interleaved(float* stereo, std::span<const float> key_power);
    void reset();
    [[nodiscard]] std::size_t key_track_index() const {
        return key_track_index_;
    }
    [[nodiscard]] float gain_db() const {
        return envelope_.gain_db();
    }
    [[nodiscard]] std::uint32_t warmup_millis() const {
        return 6U * settings_.release_millis + settings_.hold_millis + 80;
    }

  private:
    std::size_t key_track_index_;
    AssemblySidechainCompressor settings_;
    AssemblyDynamicsEnvelope envelope_;
};

} // namespace echo::audio
