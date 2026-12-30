#pragma once
#include "echo/audio/assembly.hpp"
#include "echo/audio/offline_render.hpp"
#include "echo/audio/playback.hpp"
#include "echo/audio/playback_stream.hpp"
#include <atomic>
#include <memory>
#include <optional>

namespace echo::audio {

inline constexpr int kAssemblyLoudnessOff = -2;
inline constexpr int kAssemblyLoudnessMaster = -1;

struct AssemblyLoudnessSnapshot {
    std::uint64_t measured_frames = 0;
    std::optional<float> short_term_lufs;
    float integrated_lufs = -70.0F;
    float true_peak_dbtp = -70.0F;
};

struct AssemblyColdBlock {
    std::int64_t begin_micros = 0, mix_micros = 0, mixed_micros = 0, ready_micros = 0;
    std::uint64_t first_frame = 0;
    std::size_t frames = 0, queued_frames = 0;
    PreparedPcmTiming source;
    bool preparing = false;
};

bool use_short_assembly_device_blocks(const AssemblyMixPlan& plan, bool output_guard);
struct AssemblyFaderObservation {
    SourceGainObservation track;
    SourceGainObservation bus;
};

struct AssemblyDynamicsTiming {
    AssemblyInsertAddress address;
    std::uint64_t frame = 0;
    std::size_t queued_frames = 0;
    std::int64_t submitted_micros = 0;
    std::int64_t processing_micros = 0;
    std::int64_t ready_micros = 0;
    std::int64_t device_micros = 0;
    std::uint64_t device_frame_offset = 0;
};

// A producer mixes a bounded amount ahead; the callback only copies its ring.
// No complete mixed WAV is prepared, and buffering is independent of duration.
class AssemblyPlaybackSession final : public PlaybackStream {
  public:
    enum class Mode { Buffered, Device, StandbyDevice };

    explicit AssemblyPlaybackSession(
        AssemblyMixPlan plan,
        bool apply_output_guard = true,
        std::uint64_t start_millis = 0,
        Mode mode = Mode::Buffered,
        std::shared_ptr<const std::atomic_bool> preparing_sources = {},
        int loudness_target = kAssemblyLoudnessOff,
        float audition_gain = 1.0F,
        bool trace_cold_start = false
    );
    ~AssemblyPlaybackSession() override;
    AssemblyPlaybackSession(const AssemblyPlaybackSession&) = delete;
    AssemblyPlaybackSession& operator=(const AssemblyPlaybackSession&) = delete;
    std::size_t read(float* output, std::size_t max_frames) override;
    // A standby stream can discard already-past frames while the device keeps
    // playing another stream. A non-empty read starts at exactly first_frame.
    std::size_t read_aligned(
        float* output,
        std::size_t max_frames,
        std::uint64_t first_frame,
        std::size_t lookahead_frames
    );
    void pause() override;
    void resume() override;
    void stop() override;
    void seek(std::uint64_t millis) override;
    // Control thread only; coalesces pending snapshots. Never called by read().
    bool update_mix(const AssemblyMixControls& controls);
    bool update_dynamics(const AssemblyDynamicsEdit& edit);
    [[nodiscard]] std::optional<float> dynamics_gain_db(AssemblyInsertAddress address) const;
    void monitor_loudness(int target, bool reset = false);
    [[nodiscard]] std::optional<AssemblyLoudnessSnapshot> program_loudness() const;
    std::vector<AssemblyColdBlock> cold_playback_trace() const;
    void set_audition_gain(float amplitude);
    bool begin_dynamics_observation();
    std::vector<AssemblyDynamicsTiming> finish_dynamics_observation();
    bool begin_fader_observation(std::size_t track, std::size_t bus);
    AssemblyFaderObservation finish_fader_observation();
    AssemblyTrackPeaks track_peaks() const;
    std::size_t track_count() const;
    bool is_paused() const override;
    bool is_stopped() const override;
    bool is_ended() const override;
    std::uint64_t position_frames() const;
    // The callback cannot hand off data while a seek is replacing the ring.
    std::optional<std::uint64_t> handoff_frame() const;
    // The control thread can start the standby stream at a requested seek.
    std::uint64_t handoff_start_millis() const;
    std::uint64_t position_millis() const override;
    std::uint64_t duration_millis() const override;
    std::uint64_t output_frame_count() const override;
    std::uint32_t sample_rate() const override;
    std::uint32_t channel_count() const override;
    std::size_t buffered_frames() const override;
    PlaybackMeterSnapshot meter_snapshot() const override;
    std::string error() const override;
    static constexpr std::size_t capacity_frames = 16384;

  private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace echo::audio
