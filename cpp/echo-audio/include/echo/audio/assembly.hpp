#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <variant>
#include <vector>

#include "echo/audio/adjustment.hpp"

namespace echo::audio {

inline constexpr std::size_t kMaximumAssemblyTracks = 32;
inline constexpr std::size_t kMaximumAssemblyClips = 1024;
inline constexpr std::size_t kMaximumAssemblyBuses = 8;
inline constexpr std::size_t kMaximumAssemblyInserts = 8;
inline constexpr std::uint32_t kMaximumAssemblyWarmupMillis = 12'000;
inline constexpr std::size_t kMaximumVolumeAutomationPoints = 512;
inline constexpr std::int16_t kMinimumVolumeAutomationCentibels = -9'600;
inline constexpr std::int16_t kMaximumVolumeAutomationCentibels = 1'200;
inline constexpr std::uint64_t kMaximumAssemblyDurationMillis = 14'400'000;

enum class AssemblyFadeCurve : std::uint8_t { Linear = 0, Smooth = 1, EqualPower = 2 };

class PreparedPcmSource;

struct AssemblyGainPoint {
    std::uint64_t source_millis = 0;
    std::int16_t gain_centibels = 0;
};

/// One clip over a prepared, canonical 48 kHz stereo linear asset revision.
struct AssemblyClipSource {
    std::string path;
    std::uint64_t source_start_millis = 0;
    std::uint64_t source_end_millis = 0;
    std::uint64_t timeline_start_millis = 0;
    std::int16_t gain_centibels = 0;
    std::int16_t pan_percent = 0;
    std::uint64_t fade_in_millis = 0;
    std::uint64_t fade_out_millis = 0;
    AssemblyFadeCurve fade_in_curve = AssemblyFadeCurve::Linear;
    AssemblyFadeCurve fade_out_curve = AssemblyFadeCurve::Linear;
    bool muted = false;
    bool gain_envelope_enabled = false;
    std::vector<AssemblyGainPoint> gain_envelope;
    std::shared_ptr<const PreparedPcmSource> preparing_source;
};

struct AssemblyHighPass {
    std::uint16_t cutoff_hertz = 80;
};

struct AssemblyLowPass {
    std::uint16_t cutoff_hertz = 2400;
};

struct AssemblyDynamicEq {
    std::uint16_t frequency_hertz = 3000;
    std::uint16_t q_hundredths = 150;
    std::int16_t threshold_centibels = -2600;
    std::int16_t range_centibels = -450;
    std::uint16_t attack_millis = 18;
    std::uint16_t release_millis = 160;
    bool operator==(const AssemblyDynamicEq&) const = default;
};

struct AssemblySidechainCompressor {
    std::optional<std::size_t> key_track_index;
    std::int16_t threshold_centibels = -3000;
    std::uint16_t ratio_tenths = 30;
    std::uint16_t attack_millis = 25;
    std::uint16_t hold_millis = 140;
    std::uint16_t release_millis = 320;
    std::uint16_t reduction_centibels = 600;
    bool operator==(const AssemblySidechainCompressor&) const = default;
};

using AssemblyDynamicsSettings = std::variant<AssemblyDynamicEq, AssemblySidechainCompressor>;
bool valid_assembly_dynamics(const AssemblyDynamicEq& settings, std::uint32_t sample_rate);
bool valid_assembly_dynamics(const AssemblySidechainCompressor& settings);

struct AssemblyInsertAddress {
    bool bus = false;
    std::size_t strip = 0;
    std::size_t slot = 0;
    bool operator==(const AssemblyInsertAddress&) const = default;
};

struct AssemblyDynamicsEdit {
    AssemblyInsertAddress address;
    AssemblyDynamicsSettings settings;
};

using AssemblyInsertGains = std::array<float, kMaximumAssemblyInserts>;
struct AssemblyDynamicsMeters {
    std::array<AssemblyInsertGains, kMaximumAssemblyTracks> tracks{};
    std::array<AssemblyInsertGains, kMaximumAssemblyBuses> buses{};
};

struct AssemblyInsert {
    bool enabled = true;
    std::variant<
        AssemblyHighPass,
        AssemblyLowPass,
        ParametricEqualizerAdjustment,
        AssemblyDynamicEq,
        CompressorAdjustment,
        AssemblySidechainCompressor,
        DeEsserAdjustment,
        ReverbAdjustment,
        EchoAdjustment>
        settings;
};

struct AssemblySendMix {
    std::size_t bus_index = 0;
    std::int16_t gain_centibels = 0;
};

struct AssemblyVolumePoint {
    std::uint64_t timeline_millis = 0;
    std::int16_t gain_centibels = 0;
};

struct AssemblyVolumeAutomation {
    bool enabled = false;
    std::vector<AssemblyVolumePoint> points;
};

struct AssemblyTrackMix {
    std::int16_t gain_centibels = 0;
    std::int16_t pan_percent = 0;
    bool muted = false;
    bool solo = false;
    std::vector<AssemblyClipSource> clips;
    std::vector<AssemblyInsert> inserts;
    std::optional<std::size_t> output_bus_index;
    std::vector<AssemblySendMix> sends;
    AssemblyVolumeAutomation volume_automation;
};

struct AssemblyBusMix {
    std::int16_t gain_centibels = 0;
    std::int16_t pan_percent = 0;
    bool muted = false;
    std::vector<AssemblyInsert> inserts;
    AssemblyVolumeAutomation volume_automation;
};

/// Complete deterministic mix plan shared by preview preparation and export.
struct AssemblyMixPlan {
    std::vector<AssemblyTrackMix> tracks;
    // Composition-time output window; zero end renders through the project end.
    std::uint64_t render_start_millis = 0;
    std::uint64_t render_end_millis = 0;
    std::int16_t master_gain_centibels = 0;
    bool limiter_enabled = true;
    std::int16_t limiter_ceiling_centibels = -100;
    std::uint16_t limiter_release_millis = 100;
    std::vector<AssemblyBusMix> buses;
    // Delivery can tap one bus after its inserts and fader.
    std::optional<std::size_t> render_bus_index;
    // An effect-tail audition can seek past the edit while retaining the input
    // from the start of its comparison window.
    bool keep_window_history = false;
};

// Bounded control-only snapshot; no source, timeline or DSP topology changes.
struct AssemblyTrackControls {
    std::int16_t gain_centibels = 0;
    std::int16_t pan_percent = 0;
    bool muted = false;
    bool solo = false;
    std::array<std::int16_t, kMaximumAssemblyBuses> send_gain_centibels{};
};
struct AssemblyBusControls {
    std::int16_t gain_centibels = 0;
    std::int16_t pan_percent = 0;
    bool muted = false;
};
struct AssemblyMixControls {
    std::size_t track_count = 0;
    std::array<AssemblyTrackControls, kMaximumAssemblyTracks> tracks{};
    std::int16_t master_gain_centibels = 0;
    std::size_t bus_count = 0;
    std::array<AssemblyBusControls, kMaximumAssemblyBuses> buses{};
};
struct AssemblyTrackPeak {
    float left_dbfs = -70;
    float right_dbfs = -70;
};
using AssemblyTrackPeaks = std::array<AssemblyTrackPeak, kMaximumAssemblyTracks>;
AssemblyMixControls assembly_mix_controls(const AssemblyMixPlan& plan);
bool valid_assembly_mix_controls(
    const AssemblyMixControls& controls,
    std::size_t track_count,
    std::size_t bus_count
);

} // namespace echo::audio
