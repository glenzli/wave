#pragma once

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "echo/audio/adjustment.hpp"
#include "echo/audio/playback_stream.hpp"

namespace echo::audio {

struct SourceGainTiming {
    float gain_amplitude = 1.0F;
    std::uint64_t source_frame = 0;
    std::int64_t processing_micros = 0;
    std::int64_t ready_micros = 0;
    std::int64_t device_read_micros = 0;
    std::size_t queued_frames = 0;
    std::size_t device_frame_offset = 0;
};

struct SourceGainObservation {
    std::vector<SourceGainTiming> changes;
    float peak = 0.0F;
    float max_sample_step = 0.0F;
    std::size_t nonfinite_samples = 0;
};

/// Selects preview-only safety stages without changing the authored graph.
/// Offline render disables these stages so the published file contains only
/// the user's adjustments; device playback keeps both enabled by default.
struct PlaybackPipelineOptions {
    bool apply_output_guard = true;
    bool collect_metering = true;
    bool offline_buffering = false;
    // A source render can omit detector warm-up for permanently bypassed inserts.
    bool fixed_adjustment = false;
    // Off-device window preparation still processes this many output frames
    // through the authored graph before passing audio to the consumer.
    std::uint64_t offline_discard_frames = 0;
    // Only for a source session feeding the device. Offline consumers keep
    // their full queues even when they use the same source processing graph.
    bool low_latency_device_buffering = false;
};

/// Streaming playback session over one source.
///
/// The realtime contract: a producer thread decodes the source to the
/// canonical interleaved float mixdown (48 kHz, channel-preserving) into a
/// fixed SPSC ring; `read()` is the only method the audio callback touches
/// and it performs no allocation, no FFmpeg calls, and no locking. All
/// control commands (pause/resume/seek/stop) are non-realtime and are
/// handled by the producer thread.
class PlaybackSession : public PlaybackStream {
  public:
    /// Opens (and begins decoding immediately) the source.
    ///
    /// @throws std::runtime_error when the source cannot be opened.
    explicit PlaybackSession(
        const std::string& path,
        PlaybackAdjustment adjustment = PlaybackAdjustment{},
        PlaybackPipelineOptions options = PlaybackPipelineOptions{}
    );
    // Open an untouched Original for sample-exact offline preparation near
    // first_frame. The session can include earlier resampler context. Formats
    // without a supported exact start return null.
    [[nodiscard]] static std::unique_ptr<PlaybackSession>
    open_original_window(const std::string& path, std::uint64_t first_frame);
    ~PlaybackSession() override;

    PlaybackSession(const PlaybackSession&) = delete;
    PlaybackSession& operator=(const PlaybackSession&) = delete;

    /// Audio-callback safe: copies up to `max_frames` interleaved frames into
    /// `output`, returning the number copied. Returns 0 when paused (after
    /// the ring drains), after stop, or at end of stream.
    std::size_t read(float* output, std::size_t max_frames) override;
    /// Also returns the original frame at the start of this device read, if any.
    std::size_t read(float* output, std::size_t max_frames, std::uint64_t* first_source_frame);

    /// Off-device consumer using the larger offline buffer. May wait briefly
    /// for input so the caller can check cancellation between chunks.
    std::size_t read_for_render(float* output, std::size_t max_frames);

    void pause() override;
    void resume() override;
    void stop() override;
    /// Seeks to `millis`; the producer performs the reposition at the next
    /// packet boundary and drains the ring first.
    void seek(std::uint64_t millis) override;
    /// Queues the latest source cue without waiting for the decoder to reposition.
    void request_seek(std::uint64_t millis);
    /// Updates the preview's pre-effect gain with a short ramp on the producer.
    bool update_source_gain(int centibels);
    /// Opt-in observation for one live source session. No callback allocation.
    bool begin_source_gain_observation();
    SourceGainObservation finish_source_gain_observation();
    /// Publishes a new EQ target without replacing the decoder or playback
    /// session. The producer coalesces rapid updates and crossfades filter
    /// state before the audio reaches the realtime ring.
    void update_equalizer(ParametricEqualizerAdjustment adjustment);
    /// Publishes latest-wins restoration targets without restarting playback.
    void update_restoration(RestorationAdjustment adjustment);
    /// Publishes a click-free power-line hum target without restarting.
    void update_de_hum(DeHumAdjustment adjustment);
    /// Publishes a latest-wins short-transient repair target. The node's
    /// fixed latency remains stable for the lifetime of the session.
    void update_de_click(DeClickAdjustment adjustment);
    /// Publishes a click-free stereo fault-repair target without restarting.
    void update_channel_repair(ChannelRepairAdjustment adjustment);
    /// Publishes a latest-wins compressor target. The producer applies it to
    /// the persistent detector without restarting playback.
    void update_compressor(CompressorAdjustment adjustment);
    /// Publishes a click-free algorithmic room target without restarting.
    void update_reverb(ReverbAdjustment adjustment);
    void update_space(const SpaceAdjustment& adjustment);
    /// Publishes the complete deterministic Creative VFX target atomically.
    void update_creative_vfx(CreativeVfxAdjustment adjustment);
    /// Publishes a latest-wins limiter target without restarting playback.
    void update_limiter(LimiterAdjustment adjustment);

    [[nodiscard]] bool is_paused() const override;
    [[nodiscard]] bool is_stopped() const override;
    [[nodiscard]] bool is_ended() const override;
    [[nodiscard]] std::uint64_t position_millis() const override;
    [[nodiscard]] std::uint64_t duration_millis() const override;
    /// Exact arranged output frame count after hidden intervals and gaps.
    [[nodiscard]] std::uint64_t output_frame_count() const override;
    [[nodiscard]] std::uint32_t sample_rate() const override;
    [[nodiscard]] std::uint32_t channel_count() const override;
    /// Frames currently buffered and ready for the audio callback.
    [[nodiscard]] std::size_t buffered_frames() const override;
    [[nodiscard]] PlaybackMeterSnapshot meter_snapshot() const override;

  private:
    class Impl;
    explicit PlaybackSession(std::unique_ptr<Impl> impl);
    std::unique_ptr<Impl> impl_;
};

} // namespace echo::audio
