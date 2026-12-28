#pragma once
#include "echo/audio/assembly.hpp"
#include "echo/audio/playback_stream.hpp"
#include <memory>
#include <optional>

namespace echo::audio {
// A producer mixes a bounded amount ahead; the callback only copies its ring.
// No complete mixed WAV is prepared, and buffering is independent of duration.
class AssemblyPlaybackSession final : public PlaybackStream {
  public:
    explicit AssemblyPlaybackSession(
        AssemblyMixPlan plan,
        bool apply_output_guard = true,
        std::uint64_t start_millis = 0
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
