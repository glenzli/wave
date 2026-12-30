#pragma once
#include "echo/audio/assembly.hpp"
#include "echo/audio/offline_render.hpp"
#include <memory>

namespace echo::audio {
// Stateful producer-side mix execution, shared by device audition and export.
// The device can request short blocks with the same canonical limiter context.
// Returned samples remain valid until next()/seek(); never call from a device callback.
class AssemblyMixer {
  public:
    static constexpr std::size_t block_frames = 4096;
    static constexpr std::size_t device_block_frames = 512;
    explicit AssemblyMixer(AssemblyMixPlan plan, bool device_blocks = false);
    ~AssemblyMixer();
    AssemblyMixer(const AssemblyMixer&) = delete;
    AssemblyMixer& operator=(const AssemblyMixer&) = delete;
    std::span<const float>
    next(const OfflineRenderCallbacks& callbacks = {}, bool collect_track_peaks = true);
    // Milliseconds relative to the prepared preview window. Seeking resets DSP history.
    void seek(std::uint64_t millis);
    // Producer thread only. Ramps controls over 10 ms without resetting readers.
    bool update_mix(const AssemblyMixControls& controls);
    // The immutable insert topology may be checked on the control thread.
    [[nodiscard]] bool accepts_dynamics(const AssemblyDynamicsEdit& edit) const;
    // Processor updates and meter capture remain on the mix producer.
    bool update_dynamics(const AssemblyDynamicsEdit& edit);
    [[nodiscard]] bool has_dynamics() const;
    [[nodiscard]] AssemblyDynamicsMeters dynamics_meters() const;
    // Optional post-fader bus tap for the same frames returned by next().
    void set_monitor_bus(std::optional<std::size_t> bus);
    std::span<const float> monitored_bus_samples() const;
    AssemblyTrackPeaks track_peaks() const;
    std::uint64_t frame_count() const;
    std::uint64_t position_frames() const;
    // A short block can already have mixed up to two lookahead frames.
    std::uint64_t mix_input_position_frames() const;
    std::size_t output_block_frames() const;
    float limiter_reduction_decibels() const;

  private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace echo::audio
