#include "echo/audio/playback.hpp"
#include "ffmpeg_input.hpp"
#include "playback_frame_ring.hpp"
#include "source_gain_trace.hpp"

#include "echo/audio/effect_mask_plan.hpp"
#include "echo/audio/effect_processing_chain.hpp"
#include "echo/audio/ffmpeg_include.hpp"
#include "echo/audio/freeze_vfx_processor.hpp"
#include "echo/audio/loudness_meter.hpp"
#include "echo/audio/low_cut_filter.hpp"
#include "echo/audio/output_guard.hpp"
#include "echo/audio/output_limiter.hpp"
#include "echo/audio/source_edit_plan.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <numeric>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace echo::audio {
namespace {

constexpr int kCanonicalSampleRate = 48000;
constexpr std::size_t kRingCapacityFrames = 4096;       // 85 ms at 48 kHz
constexpr std::size_t kInitialDeviceQueueFrames = 1536; // 32 ms at 48 kHz
constexpr unsigned kRefilledDeviceReads = 6;
constexpr std::uint64_t kOfflineRingCapacityFrames = 65'536;
constexpr std::uint64_t kSeekWaitTimeoutMillis = 50;
constexpr unsigned kSourceGainRampFrames = kCanonicalSampleRate / 200; // 5 ms
constexpr std::uint64_t kReadGateClosed = std::uint64_t{1} << 63U;
constexpr std::uint64_t kReaderCountMask = ~kReadGateClosed;
std::string av_error_text(int code) {
    char buffer[AV_ERROR_MAX_STRING_SIZE] = {0};
    av_strerror(code, buffer, sizeof(buffer));
    return buffer;
}

[[noreturn]] void fail(const std::string& message) {
    throw std::runtime_error(message);
}

class FormatContext {
  public:
    ~FormatContext() {
        if (ptr_ != nullptr) {
            avformat_close_input(&ptr_);
        }
    }

    AVFormatContext** slot() {
        return &ptr_;
    }
    AVFormatContext* get() const {
        return ptr_;
    }

  private:
    AVFormatContext* ptr_ = nullptr;
};

struct DecoderContextDeleter {
    void operator()(AVCodecContext* context) const {
        avcodec_free_context(&context);
    }
};

struct PacketDeleter {
    void operator()(AVPacket* packet) const {
        av_packet_free(&packet);
    }
};

struct FrameDeleter {
    void operator()(AVFrame* frame) const {
        av_frame_free(&frame);
    }
};

struct SwrDeleter {
    void operator()(SwrContext* context) const {
        swr_free(&context);
    }
};

std::uint64_t pcm_window_grid_millis(const AVFormatContext* format, const AVStream* stream) {
    if (!format->iformat || std::string_view(format->iformat->name) != "wav"
        || (stream->start_time != 0 && stream->start_time != AV_NOPTS_VALUE))
        return 0;
    const auto* codec = stream->codecpar;
    const auto rate = codec->sample_rate;
    if ((rate != 16'000 && rate != 24'000 && rate != 44'100 && rate != 48'000)
        || av_cmp_q(stream->time_base, AVRational{1, rate}) != 0
        || (codec->ch_layout.nb_channels != 1 && codec->ch_layout.nb_channels != 2))
        return 0;
    switch (codec->codec_id) {
    case AV_CODEC_ID_PCM_S16LE:
    case AV_CODEC_ID_PCM_S24LE:
    case AV_CODEC_ID_PCM_S32LE:
    case AV_CODEC_ID_PCM_F32LE:
        // On this grid both input and 48 kHz output are on whole frames.
        // A fresh resampler then has the same phase as the sequential one.
        return static_cast<std::uint64_t>(1000 / std::gcd(rate, 1000));
    default:
        return 0;
    }
}

std::uint64_t window_preroll_millis(std::uint64_t target, std::uint64_t grid) {
    constexpr std::uint64_t preroll_millis = 128;
    const auto context = target - std::min(target, preroll_millis);
    return (context / grid) * grid;
}

} // namespace

class PlaybackSession::Impl {
  public:
    Impl(
        const std::string& path,
        PlaybackAdjustment adjustment,
        PlaybackPipelineOptions options,
        std::optional<std::uint64_t> original_window_frame = std::nullopt
    ) :
        path_(path), options_(options),
        low_latency_device_(options.low_latency_device_buffering && !options.offline_buffering) {
        if (options_.offline_discard_frames != 0 && !options_.offline_buffering)
            throw std::invalid_argument("discarding processed frames requires offline buffering");
        AVFormatContext** format_slot = format_.slot();
        int result = open_audio_input(format_slot, path);
        if (result < 0) {
            fail("cannot open " + path + ": " + av_error_text(result));
        }
        result = avformat_find_stream_info(format_.get(), nullptr);
        if (result < 0) {
            fail("cannot read stream info for " + path + ": " + av_error_text(result));
        }
        const AVStream* stream = find_audio_stream();
        if (stream == nullptr) {
            fail("no audio stream in " + path);
        }
        stream_index_ = stream->index;
        const AVCodecParameters* codecpar = stream->codecpar;
        const auto window_grid =
            original_window_frame ? pcm_window_grid_millis(format_.get(), stream) : 0;
        if (original_window_frame && window_grid == 0 && codecpar->codec_id != AV_CODEC_ID_AAC)
            return;
        duration_millis_ =
            static_cast<std::uint64_t>(audio_duration(format_.get(), stream, AVRational{1, 1000}));
        if (original_window_frame) {
            const auto target_millis = *original_window_frame / (kCanonicalSampleRate / 1000);
            if (target_millis >= duration_millis_)
                return;
            if (window_grid != 0) {
                adjustment.trim_start_millis = window_preroll_millis(target_millis, window_grid);
            } else {
                // AAC can depend on decoder history, including priming and
                // perceptual noise substitution. Decode from the beginning
                // but omit earlier frames from the offline output.
                original_window_decode_from_start_ = true;
                adjustment.trim_start_millis = target_millis;
            }
        }
        source_duration_frames_ = static_cast<std::uint64_t>(
            audio_duration(format_.get(), stream, AVRational{1, kCanonicalSampleRate})
        );
        adjustment_ = std::make_unique<PreparedAdjustment>(
            adjustment,
            duration_millis_,
            kCanonicalSampleRate
        );
        requested_gain_.store(adjustment_->gain_amplitude(), std::memory_order_relaxed);
        source_edit_plan_ =
            std::make_unique<SourceEditPlan>(adjustment, duration_millis_, kCanonicalSampleRate);
        effect_mask_plan_ =
            std::make_unique<EffectMaskPlan>(adjustment, *adjustment_, kCanonicalSampleRate);

        const AVCodec* decoder = avcodec_find_decoder(codecpar->codec_id);
        if (decoder == nullptr) {
            fail("no decoder for codec " + std::string(avcodec_get_name(codecpar->codec_id)));
        }
        codec_.reset(avcodec_alloc_context3(decoder));
        if (codec_ == nullptr) {
            fail("cannot allocate decoder context");
        }
        result = avcodec_parameters_to_context(codec_.get(), codecpar);
        if (result < 0) {
            fail("cannot initialize decoder context: " + av_error_text(result));
        }
        result = avcodec_open2(codec_.get(), decoder, nullptr);
        if (result < 0) {
            fail("cannot open decoder: " + av_error_text(result));
        }

        // Playback always drives a stereo device sink: mono sources are
        // upmixed by the resampler, stereo sources pass through. Keeping the
        // device format stable lets the Qt controller reuse one sink across
        // plays (disposing CoreAudio units on replay crashes Qt 6.11).
        constexpr std::uint32_t kPlaybackChannels = 2;
        AVChannelLayout output_layout;
        av_channel_layout_default(&output_layout, kPlaybackChannels);
        SwrContext* raw_swr = swr_alloc();
        if (raw_swr == nullptr) {
            fail("cannot allocate resampler");
        }
        swr_.reset(raw_swr);
        result = swr_alloc_set_opts2(
            &raw_swr,
            &output_layout,
            AV_SAMPLE_FMT_FLTP,
            kCanonicalSampleRate,
            &codec_->ch_layout,
            codec_->sample_fmt,
            codec_->sample_rate,
            0,
            nullptr
        );
        if (result < 0) {
            fail("cannot configure resampler: " + av_error_text(result));
        }
        result = swr_init(raw_swr);
        if (result < 0) {
            fail("cannot initialize resampler: " + av_error_text(result));
        }
        channel_count_ = kPlaybackChannels;
        if (!adjustment.spectral_repair.empty()
            || (adjustment.profiled_noise_reduction
                && adjustment.profiled_noise_reduction->enabled)) {
            spectral_repair_stream_ = std::make_unique<SpectralRepairStream>(
                kCanonicalSampleRate,
                channel_count_,
                adjustment.spectral_repair,
                adjustment.profiled_noise_reduction
            );
            spectral_scratch_.resize(4096 * channel_count_);
            spectral_source_frames_.resize(4096, kNoSourceFrame);
        }
        low_cut_filter_ = std::make_unique<LowCutFilter>(
            adjustment_->low_cut_hertz(),
            kCanonicalSampleRate,
            channel_count_
        );
        output_limiter_ =
            std::make_unique<OutputLimiter>(adjustment_->limiter(), kCanonicalSampleRate);
        output_guard_ = std::make_unique<OutputGuard>(kCanonicalSampleRate);
        loudness_meter_ = std::make_unique<LoudnessMeter>(kCanonicalSampleRate, channel_count_);
        pending_equalizer_ = adjustment_->equalizer();
        pending_restoration_ = adjustment_->restoration();
        pending_de_hum_ = adjustment_->de_hum();
        pending_de_click_ = adjustment_->de_click();
        pending_channel_repair_ = adjustment_->channel_repair();
        pending_compressor_ = adjustment_->compressor();
        pending_reverb_ = adjustment_->reverb();
        pending_space_ = adjustment_->space();
        pending_creative_vfx_ = adjustment_->creative_vfx();
        pending_limiter_ = adjustment_->limiter();
        const auto chain = adjustment_->effect_chain();
        freeze_node_active_ =
            std::find(
                chain.begin(),
                chain.begin() + static_cast<std::ptrdiff_t>(adjustment_->effect_chain_count()),
                EffectNodeKind::FreezeVfx
            )
            != chain.begin() + static_cast<std::ptrdiff_t>(adjustment_->effect_chain_count());
        initial_freeze_enabled_ = pending_creative_vfx_.freeze.enabled;
        freeze_capture_source_millis_ = pending_creative_vfx_.freeze.capture_source_millis;
        if (freeze_node_active_ && initial_freeze_enabled_) {
            validate_freeze_source_anchor(pending_creative_vfx_.freeze);
        }

        const auto buffer_frames =
            options_.offline_buffering ? kOfflineRingCapacityFrames : kRingCapacityFrames;
        ring_ = std::make_unique<PlaybackFrameRing>(buffer_frames, channel_count_);
        packet_.reset(av_packet_alloc());
        frame_.reset(av_frame_alloc());
        if (packet_ == nullptr || frame_ == nullptr) {
            fail("cannot allocate decode buffers");
        }
    }

    ~Impl() {
        stop();
        if (thread_.joinable()) {
            thread_.join();
        }
    }

    std::size_t
    read(float* output, std::size_t max_frames, std::uint64_t* first_source_frame = nullptr) {
        const auto device_block = std::min(max_frames, kRingCapacityFrames);
        if (low_latency_device_) {
            const auto three_blocks = std::min(kRingCapacityFrames, device_block * 3);
            if (three_blocks > normal_device_queue_frames_) {
                normal_device_queue_frames_ = three_blocks;
                refilled_device_reads_ = 0;
            }
            if (three_blocks > device_queue_limit_.load(std::memory_order_relaxed))
                device_queue_limit_.store(three_blocks, std::memory_order_relaxed);
        }
        const auto generation = requested_seek_generation_.load(std::memory_order_acquire);
        if (stopped_.load(std::memory_order_acquire)
            || completed_seek_generation_.load(std::memory_order_acquire) != generation) {
            return 0;
        }
        std::uint64_t gate = read_gate_.load(std::memory_order_seq_cst);
        while ((gate & kReadGateClosed) == 0U) {
            if ((gate & kReaderCountMask) == kReaderCountMask) {
                return 0;
            }
            if (read_gate_.compare_exchange_weak(
                    gate,
                    gate + 1U,
                    std::memory_order_seq_cst,
                    std::memory_order_seq_cst
                )) {
                break;
            }
        }
        if ((gate & kReadGateClosed) != 0U) {
            return 0;
        }
        // The decoder may have replaced the ring before we acquired the reader gate.
        if (requested_seek_generation_.load(std::memory_order_acquire) != generation) {
            read_gate_.fetch_sub(1, std::memory_order_seq_cst);
            return 0;
        }
        const bool first_device_read =
            !options_.offline_buffering && (generation != 0 || low_latency_device_)
            && consumed_seek_generation_.load(std::memory_order_relaxed) != generation;
        const auto buffered = first_device_read || low_latency_device_ ? ring_->available() : 0;
        if (first_device_read && !ended_.load(std::memory_order_acquire)
            && buffered < device_block) {
            // A demux packet can end a few samples past the cue. Wait for a full
            // device block so playback does not start with sound followed by silence.
            read_gate_.fetch_sub(1, std::memory_order_seq_cst);
            return 0;
        }
        if (low_latency_device_)
            observe_device_reserve(buffered, device_block, first_device_read);
        std::uint64_t last_source_frame = kNoSourceFrame;
        std::uint64_t first_observed_frame = kNoSourceFrame;
        auto* trace = active_gain_trace_.load(std::memory_order_acquire);
        const std::size_t frames = ring_->read(
            output,
            max_frames,
            &last_source_frame,
            trace ? &first_observed_frame : first_source_frame
        );
        if (last_source_frame != kNoSourceFrame) {
            position_source_frame_.store(last_source_frame + 1, std::memory_order_relaxed);
        }
        const std::uint64_t exit_gate = read_gate_.fetch_sub(1, std::memory_order_seq_cst);
        const bool stale =
            (exit_gate & kReadGateClosed) != 0U
            || requested_seek_generation_.load(std::memory_order_acquire) != generation;
        if (stale) {
            std::fill_n(output, frames * channel_count_, 0.0F);
            return 0;
        }
        if (first_device_read && frames != 0) {
            consumed_seek_generation_.store(generation, std::memory_order_relaxed);
        }
        if (trace && frames != 0) {
            if (first_source_frame != nullptr)
                *first_source_frame = first_observed_frame;
            trace->device_read(
                output,
                frames,
                channel_count_,
                first_observed_frame,
                last_source_frame
            );
        }
        return frames;
    }

    std::size_t read_for_render(float* output, std::size_t max_frames) {
        if (!options_.offline_buffering)
            throw std::logic_error("render reads require offline buffering");
        std::unique_lock lock(control_mutex_);
        control_cv_.wait_for(lock, std::chrono::milliseconds(10), [this] {
            return buffered_frames() > 0 || is_ended() || is_stopped();
        });
        const auto frames = read(output, max_frames);
        if (frames != 0)
            control_cv_.notify_one();
        return frames;
    }

    void pause() {
        std::lock_guard<std::mutex> lock(control_mutex_);
        paused_ = true;
        control_cv_.notify_one();
    }

    void resume() {
        std::lock_guard<std::mutex> lock(control_mutex_);
        paused_ = false;
        control_cv_.notify_one();
    }

    void stop() {
        {
            std::lock_guard<std::mutex> lock(control_mutex_);
            stopped_ = true;
            control_cv_.notify_one();
        }
        if (thread_.joinable()) {
            thread_.join();
        }
    }

    void seek(std::uint64_t millis) {
        const auto generation = request_seek(millis);
        const auto deadline =
            std::chrono::steady_clock::now() + std::chrono::milliseconds(kSeekWaitTimeoutMillis);
        while (completed_seek_generation_.load(std::memory_order_acquire) < generation
               && std::chrono::steady_clock::now() < deadline) {
            std::this_thread::yield();
        }
    }

    std::uint64_t request_seek(std::uint64_t millis) {
        const auto clamped = source_edit_plan_->clamp_source_seek_millis(millis);
        std::lock_guard lock(control_mutex_);
        pending_seek_millis_.store(clamped, std::memory_order_relaxed);
        const auto generation =
            requested_seek_generation_.fetch_add(1, std::memory_order_release) + 1;
        seek_requested_ = true;
        control_cv_.notify_one();
        return generation;
    }

    bool update_source_gain(int centibels) {
        if (options_.fixed_adjustment || centibels < -2400 || centibels > 1200)
            return false;
        requested_gain_.store(
            std::pow(10.0F, static_cast<float>(centibels) / 2000.0F),
            std::memory_order_relaxed
        );
        return true;
    }

    bool begin_source_gain_observation() {
        if (gain_trace_ || channel_count_ > 2)
            return false;
        gain_trace_ = std::make_unique<SourceGainTrace>();
        active_gain_trace_.store(gain_trace_.get(), std::memory_order_release);
        return true;
    }

    SourceGainObservation finish_source_gain_observation() {
        const auto* trace = active_gain_trace_.exchange(nullptr, std::memory_order_acq_rel);
        return trace ? trace->snapshot() : SourceGainObservation{};
    }

    void update_equalizer(ParametricEqualizerAdjustment adjustment) {
        EffectProcessingChain::validate_equalizer(adjustment, kCanonicalSampleRate, channel_count_);
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_equalizer_ = adjustment;
            equalizer_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_restoration(RestorationAdjustment adjustment) {
        EffectProcessingChain::validate_restoration(
            adjustment,
            kCanonicalSampleRate,
            channel_count_
        );
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_restoration_ = adjustment;
            restoration_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_de_hum(DeHumAdjustment adjustment) {
        EffectProcessingChain::validate_de_hum(adjustment, kCanonicalSampleRate, channel_count_);
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_de_hum_ = adjustment;
            de_hum_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_de_click(DeClickAdjustment adjustment) {
        EffectProcessingChain::validate_de_click(adjustment, kCanonicalSampleRate, channel_count_);
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_de_click_ = adjustment;
            de_click_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_channel_repair(ChannelRepairAdjustment adjustment) {
        EffectProcessingChain::validate_channel_repair(
            adjustment,
            kCanonicalSampleRate,
            channel_count_
        );
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_channel_repair_ = adjustment;
            channel_repair_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_compressor(CompressorAdjustment adjustment) {
        EffectProcessingChain::validate_compressor(adjustment, kCanonicalSampleRate);
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_compressor_ = adjustment;
            compressor_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_limiter(LimiterAdjustment adjustment) {
        [[maybe_unused]] const OutputLimiter validation(adjustment, kCanonicalSampleRate);
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_limiter_ = adjustment;
            limiter_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_reverb(ReverbAdjustment adjustment) {
        EffectProcessingChain::validate_reverb(adjustment, kCanonicalSampleRate, channel_count_);
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_reverb_ = adjustment;
            reverb_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_space(const SpaceAdjustment& adjustment) {
        EffectProcessingChain::validate_space(adjustment, kCanonicalSampleRate, channel_count_);
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_space_ = adjustment;
            space_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    void update_creative_vfx(CreativeVfxAdjustment adjustment) {
        EffectProcessingChain::validate_scene_vfx(
            adjustment.scene,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_delay_vfx(
            adjustment.delay,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_modulation_vfx(
            adjustment.modulation,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_transform_vfx(
            adjustment.transform,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_digital_degrade_vfx(
            adjustment.digital_degrade,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_drive_vfx(
            adjustment.drive,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_rotary_vfx(
            adjustment.rotary,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_freeze_vfx(
            adjustment.freeze,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_granular_vfx(
            adjustment.granular,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_tape_vfx(
            adjustment.tape,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_pitch_vfx(
            adjustment.pitch,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_auto_wah_vfx(
            adjustment.auto_wah,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_stereo_vfx(
            adjustment.stereo,
            kCanonicalSampleRate,
            channel_count_
        );
        EffectProcessingChain::validate_beat_repeat_vfx(
            adjustment.beat_repeat,
            kCanonicalSampleRate,
            channel_count_
        );
        if (adjustment.freeze.capture_source_millis != freeze_capture_source_millis_) {
            throw std::invalid_argument(
                "freeze capture anchor changes require a new playback session"
            );
        }
        if (adjustment.freeze.enabled && !initial_freeze_enabled_) {
            throw std::invalid_argument("enabling freeze requires a prepared playback session");
        }
        if (adjustment.freeze.enabled) {
            validate_freeze_source_anchor(adjustment.freeze);
        }
        {
            std::lock_guard<std::mutex> lock(effect_mutex_);
            pending_creative_vfx_ = adjustment;
            creative_vfx_update_pending_ = true;
        }
        control_cv_.notify_one();
    }

    bool is_paused() const {
        return paused_.load(std::memory_order_acquire);
    }

    bool is_stopped() const {
        return stopped_.load(std::memory_order_acquire);
    }

    bool is_ended() const {
        return ended_.load(std::memory_order_acquire) && !seek_pending();
    }

    std::uint64_t position_millis() const {
        if (seek_pending())
            return pending_seek_millis_.load(std::memory_order_relaxed);
        const std::uint64_t frames = position_source_frame_.load(std::memory_order_relaxed);
        return frames * 1000 / kCanonicalSampleRate;
    }

    std::size_t buffered_frames() const {
        return seek_pending() ? 0 : ring_->available();
    }

    std::uint64_t duration_millis() const {
        return duration_millis_;
    }
    std::uint64_t output_frame_count() const {
        return source_edit_plan_->output_frame_count();
    }
    std::uint32_t sample_rate() const {
        return kCanonicalSampleRate;
    }
    std::uint32_t channel_count() const {
        return channel_count_;
    }

    PlaybackMeterSnapshot meter_snapshot() const {
        return {
            .momentary_lufs = momentary_lufs_.load(std::memory_order_acquire),
            .output_peak_dbfs = output_peak_dbfs_.load(std::memory_order_acquire),
            .gain_reduction_decibels = gain_reduction_decibels_.load(std::memory_order_acquire),
            .limiter_reduction_decibels =
                limiter_reduction_decibels_.load(std::memory_order_acquire),
        };
    }

    /// Starts the producer thread. Called from the public constructor.
    void start() {
        thread_ = std::thread(&Impl::producer_loop, this);
    }
    [[nodiscard]] bool ready_for_output() const {
        return ring_ != nullptr;
    }

  private:
    void validate_freeze_source_anchor(FreezeVfxAdjustment adjustment) const {
        const std::uint64_t capture_frame =
            adjustment.capture_source_millis * kCanonicalSampleRate / 1000U;
        const std::uint64_t plan_start = source_edit_plan_->start_frame();
        const std::uint64_t plan_end = source_edit_plan_->end_frame();
        if (capture_frame < plan_start
            || capture_frame - plan_start < FreezeVfxProcessor::latency_frames()
            || capture_frame >= plan_end) {
            throw std::invalid_argument(
                "freeze capture requires 4096 reachable source frames inside the edit"
            );
        }
        const std::uint64_t pre_roll_start = capture_frame - FreezeVfxProcessor::latency_frames();
        for (std::uint64_t frame = pre_roll_start; frame <= capture_frame; ++frame) {
            const SourceEditFrame edit = source_edit_plan_->frame_at(frame);
            if (!edit.emitted || edit.gap_after_frames != 0) {
                throw std::invalid_argument(
                    "freeze capture pre-roll cannot cross hidden source frames or authored gaps"
                );
            }
        }
    }

    const AVStream* find_audio_stream() const {
        for (unsigned int index = 0; index < format_.get()->nb_streams; ++index) {
            const AVStream* candidate = format_.get()->streams[index];
            if (candidate->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) {
                return candidate;
            }
        }
        return nullptr;
    }

    bool perform_seek(std::uint64_t millis, bool initial = false) {
        const std::uint64_t target_source_frame = millis * kCanonicalSampleRate / 1000U;
        std::uint64_t decode_start_frame =
            initial && original_window_decode_from_start_ ? 0 : target_source_frame;
        if (freeze_node_active_ && initial_freeze_enabled_
            && target_source_frame > source_edit_plan_->start_frame()) {
            // Freeze itself needs only its fixed 4096-frame window, but its
            // future captured bank also depends on causal upstream state
            // (resampling and the low-cut filter). Rebuild from the edit start
            // for every nonzero seek, then discard everything before target.
            decode_start_frame = source_edit_plan_->start_frame();
        }
        const AVStream* stream = format_.get()->streams[stream_index_];
        const std::int64_t timestamp = av_rescale_q(
                                           static_cast<std::int64_t>(decode_start_frame),
                                           AVRational{1, kCanonicalSampleRate},
                                           stream->time_base
                                       )
                                       + audio_start_time(format_.get(), stream);
        // Keep the demuxer's initial priming packets. Seeking to zero before the
        // first decode can discard a negative-PTS AAC packet but retain its skip
        // count, losing the first audible frame.
        // Millisecond container timestamps cannot identify an exact sample at
        // a new trim boundary. Initial renders decode the prefix and discard it
        // through the existing source-frame gate; interactive seeks stay indexed.
        const bool coarse_clock = static_cast<int64_t>(stream->time_base.num) * codec_->sample_rate
                                  > stream->time_base.den;
        if (!initial || (decode_start_frame != 0 && !coarse_clock)) {
            const auto preroll =
                (codec_->frame_size > 0 || av_get_bits_per_sample(codec_->codec_id) == 0)
                    ? av_rescale_q(
                          std::max(4096, codec_->frame_size * 4),
                          AVRational{1, codec_->sample_rate},
                          stream->time_base
                      )
                    : 0;
            const int result = av_seek_frame(
                format_.get(),
                stream_index_,
                timestamp - preroll,
                AVSEEK_FLAG_BACKWARD
            );
            if (result < 0) {
                return false;
            }
            avcodec_flush_buffers(codec_.get());
        }
        swr_close(swr_.get());
        if (swr_init(swr_.get()) < 0) {
            fail("cannot reset resampler after seek");
        }
        decoded_frame_cursor_ = decode_start_frame;
        decode_cursor_initialized_ = false;
        check_original_prefix_clock_ = initial && original_window_decode_from_start_;
        original_prefix_samples_ = 0;
        offline_frames_to_discard_ = initial ? options_.offline_discard_frames : 0;
        minimum_decode_frame_ = decoded_frame_cursor_;
        minimum_publish_source_frame_ = target_source_frame;
        pre_roll_discarding_ = decode_start_frame < target_source_frame;
        pending_gap_frames_ = 0;
        source_gain_ = gain_target_ = requested_gain_.load(std::memory_order_relaxed);
        gain_ramp_remaining_ = 0;
        low_cut_filter_->reset();
        if (spectral_repair_stream_ != nullptr) {
            spectral_repair_stream_->reset();
        }
        // Granular intentionally starts a fresh processor-input timeline on
        // seek; unlike Freeze, it does not reconstruct pre-seek texture state.
        effect_chain_->reset();
        output_limiter_->reset();
        if (options_.apply_output_guard) {
            output_guard_->reset();
        }
        if (options_.collect_metering) {
            loudness_meter_->reset();
        }
        momentary_lufs_.store(-70.0F, std::memory_order_release);
        output_peak_dbfs_.store(-70.0F, std::memory_order_release);
        gain_reduction_decibels_.store(0.0F, std::memory_order_release);
        limiter_reduction_decibels_.store(0.0F, std::memory_order_release);

        std::uint64_t gate = read_gate_.load(std::memory_order_seq_cst);
        while (true) {
            if ((gate & kReadGateClosed) != 0U) {
                throw std::logic_error("playback read gate is already closed");
            }
            if (read_gate_.compare_exchange_weak(
                    gate,
                    gate | kReadGateClosed,
                    std::memory_order_seq_cst,
                    std::memory_order_seq_cst
                )) {
                break;
            }
        }
        while ((read_gate_.load(std::memory_order_seq_cst) & kReaderCountMask) != 0U) {
            std::this_thread::yield();
        }
        ring_->reset();
        position_source_frame_.store(target_source_frame, std::memory_order_relaxed);
        read_gate_.store(0, std::memory_order_seq_cst);
        return true;
    }

    void observe_device_reserve(std::size_t buffered, std::size_t block, bool first_read) {
        if (first_read || block == 0 || ended_.load(std::memory_order_acquire)
            || paused_.load(std::memory_order_relaxed)) {
            refilled_device_reads_ = 0;
            return;
        }
        const auto limit = device_queue_limit_.load(std::memory_order_relaxed);
        if (buffered < block * 2) {
            // Add one callback of reserve when the producer is running late.
            device_queue_limit_.store(
                std::min(kRingCapacityFrames, limit + block),
                std::memory_order_relaxed
            );
            refilled_device_reads_ = 0;
        } else if (limit > normal_device_queue_frames_) {
            if (buffered < limit - block) {
                refilled_device_reads_ = 0;
            } else if (++refilled_device_reads_ == kRefilledDeviceReads) {
                device_queue_limit_.store(normal_device_queue_frames_, std::memory_order_relaxed);
                refilled_device_reads_ = 0;
            }
        }
    }

    std::size_t wait_for_ring_space() {
        while (true) {
            if (seek_pending())
                return 0;
            auto writable = ring_->writable();
            if (low_latency_device_) {
                const auto buffered = kRingCapacityFrames - writable;
                const auto limit = device_queue_limit_.load(std::memory_order_relaxed);
                writable = buffered < limit ? limit - buffered : 0;
            }
            if (writable > 0) {
                return writable;
            }
            std::unique_lock<std::mutex> lock(control_mutex_);
            if (options_.offline_buffering) {
                control_cv_.wait(lock, [this] {
                    return ring_->writable() != 0 || stopped_ || seek_requested_;
                });
            } else {
                control_cv_.wait_for(lock, std::chrono::milliseconds(1));
            }
            if (stopped_ || seek_requested_) {
                return 0;
            }
        }
    }

    bool seek_pending() const {
        return completed_seek_generation_.load(std::memory_order_acquire)
               != requested_seek_generation_.load(std::memory_order_acquire);
    }

    void refresh_source_gain() {
        const auto requested = requested_gain_.load(std::memory_order_relaxed);
        if (requested == gain_target_)
            return;
        gain_target_ = requested;
        gain_step_ = (gain_target_ - source_gain_) / kSourceGainRampFrames;
        gain_ramp_remaining_ = kSourceGainRampFrames;
    }

    float next_source_gain(std::uint64_t source_frame) {
        if (gain_ramp_remaining_ != 0) {
            if (gain_ramp_remaining_ == kSourceGainRampFrames) {
                if (auto* trace = active_gain_trace_.load(std::memory_order_acquire))
                    trace->start_ramp(gain_target_, source_frame, ring_->available());
            }
            --gain_ramp_remaining_;
            source_gain_ = gain_ramp_remaining_ != 0 ? source_gain_ + gain_step_ : gain_target_;
        }
        return source_gain_;
    }

    void apply_pending_effect_updates() {
        std::lock_guard<std::mutex> lock(effect_mutex_);
        if (equalizer_update_pending_) {
            effect_chain_->update_equalizer(pending_equalizer_);
            equalizer_update_pending_ = false;
        }
        if (restoration_update_pending_) {
            effect_chain_->update_restoration(pending_restoration_);
            restoration_update_pending_ = false;
        }
        if (de_hum_update_pending_) {
            effect_chain_->update_de_hum(pending_de_hum_);
            de_hum_update_pending_ = false;
        }
        if (de_click_update_pending_) {
            effect_chain_->update_de_click(pending_de_click_);
            de_click_update_pending_ = false;
        }
        if (channel_repair_update_pending_) {
            effect_chain_->update_channel_repair(pending_channel_repair_);
            channel_repair_update_pending_ = false;
        }
        if (compressor_update_pending_) {
            effect_chain_->update_compressor(pending_compressor_);
            compressor_update_pending_ = false;
        }
        if (limiter_update_pending_) {
            output_limiter_->update(pending_limiter_);
            limiter_update_pending_ = false;
        }
        if (reverb_update_pending_) {
            effect_chain_->update_reverb(pending_reverb_);
            reverb_update_pending_ = false;
        }
        if (space_update_pending_) {
            try {
                effect_chain_->update_space(pending_space_);
            } catch (...) {
                // Keep the currently audible bank when a replacement cannot
                // be built; the UI retains the authored selection and can
                // retry after the local artifact is repaired.
            }
            space_update_pending_ = false;
        }
        if (creative_vfx_update_pending_) {
            effect_chain_->update_scene_vfx(pending_creative_vfx_.scene);
            effect_chain_->update_delay_vfx(pending_creative_vfx_.delay);
            effect_chain_->update_modulation_vfx(pending_creative_vfx_.modulation);
            effect_chain_->update_transform_vfx(pending_creative_vfx_.transform);
            effect_chain_->update_digital_degrade_vfx(pending_creative_vfx_.digital_degrade);
            effect_chain_->update_drive_vfx(pending_creative_vfx_.drive);
            effect_chain_->update_rotary_vfx(pending_creative_vfx_.rotary);
            effect_chain_->update_freeze_vfx(pending_creative_vfx_.freeze);
            effect_chain_->update_granular_vfx(pending_creative_vfx_.granular);
            effect_chain_->update_tape_vfx(pending_creative_vfx_.tape);
            effect_chain_->update_pitch_vfx(pending_creative_vfx_.pitch);
            effect_chain_->update_auto_wah_vfx(pending_creative_vfx_.auto_wah);
            effect_chain_->update_stereo_vfx(pending_creative_vfx_.stereo);
            effect_chain_->update_beat_repeat_vfx(pending_creative_vfx_.beat_repeat);
            creative_vfx_update_pending_ = false;
        }
    }

    void publish_processed(float* samples, std::uint64_t* source_frames, std::size_t frame_count) {
        if (frame_count == 0) {
            return;
        }
        for (std::size_t frame = 0; frame < frame_count; ++frame) {
            const float envelope = source_frames[frame] == kNoSourceFrame
                                       ? 1.0F
                                       : adjustment_->envelope_at(source_frames[frame]);
            for (std::size_t channel = 0; channel < channel_count_; ++channel) {
                samples[frame * channel_count_ + channel] *= envelope;
            }
        }
        output_limiter_->process_interleaved(samples, frame_count, channel_count_);
        if (options_.apply_output_guard) {
            output_guard_->process_interleaved(samples, frame_count, channel_count_);
        }
        if (pre_roll_discarding_) {
            std::size_t first_publish_frame = frame_count;
            for (std::size_t frame = 0; frame < frame_count; ++frame) {
                if (source_frames[frame] != kNoSourceFrame
                    && source_frames[frame] >= minimum_publish_source_frame_) {
                    first_publish_frame = frame;
                    break;
                }
            }
            if (first_publish_frame == frame_count) {
                return;
            }
            if (first_publish_frame != 0) {
                std::memmove(
                    samples,
                    samples + first_publish_frame * channel_count_,
                    (frame_count - first_publish_frame) * channel_count_ * sizeof(float)
                );
                std::memmove(
                    source_frames,
                    source_frames + first_publish_frame,
                    (frame_count - first_publish_frame) * sizeof(std::uint64_t)
                );
                frame_count -= first_publish_frame;
            }
            pre_roll_discarding_ = false;
            if (options_.collect_metering) {
                loudness_meter_->reset();
            }
        }
        if (offline_frames_to_discard_ != 0) {
            // The effect chain and limiter have already consumed the prefix.
            // Only its transfer to the offline renderer is suppressed.
            const auto skipped = static_cast<std::size_t>(
                std::min<std::uint64_t>(offline_frames_to_discard_, frame_count)
            );
            offline_frames_to_discard_ -= skipped;
            frame_count -= skipped;
            if (frame_count == 0)
                return;
            samples += skipped * channel_count_;
            source_frames += skipped;
        }
        if (options_.collect_metering) {
            loudness_meter_->process_interleaved(samples, frame_count, channel_count_);
            const LoudnessSnapshot loudness = loudness_meter_->snapshot();
            momentary_lufs_.store(loudness.momentary_lufs, std::memory_order_release);
            output_peak_dbfs_.store(loudness.sample_peak_dbfs, std::memory_order_release);
        }
        gain_reduction_decibels_.store(
            effect_chain_->gain_reduction_decibels(),
            std::memory_order_release
        );
        limiter_reduction_decibels_.store(
            output_limiter_->gain_reduction_decibels(),
            std::memory_order_release
        );
        if (auto* trace = active_gain_trace_.load(std::memory_order_acquire)) {
            for (auto index = frame_count; index > 0; --index) {
                if (source_frames[index - 1] != kNoSourceFrame) {
                    trace->publish(source_frames[index - 1]);
                    break;
                }
            }
        }
        const std::size_t pushed = ring_->write(samples, source_frames, frame_count);
        if (pushed != frame_count) {
            throw std::logic_error("effect output exceeded reserved playback ring capacity");
        }
        if (options_.offline_buffering && pushed != 0) {
            std::lock_guard lock(control_mutex_);
            control_cv_.notify_one();
        }
    }

    bool
    finish_effect_chain(float* scratch, std::uint64_t* source_frames, std::size_t scratch_frames) {
        while (effect_chain_->pending_output_frames() > 0) {
            const std::size_t writable = wait_for_ring_space();
            if (writable == 0) {
                return false;
            }
            apply_pending_effect_updates();
            const std::size_t capacity = std::min(scratch_frames, writable);
            const std::size_t produced =
                effect_chain_->finish_interleaved(scratch, source_frames, capacity, channel_count_);
            publish_processed(scratch, source_frames, produced);
        }
        return true;
    }

    bool feed_resampled(
        const float* const* planes,
        std::size_t sample_count,
        float* scratch,
        std::uint64_t* source_frames,
        std::size_t scratch_frames
    ) {
        const std::uint64_t frame_start = decoded_frame_cursor_;
        const std::uint64_t frame_end = frame_start + static_cast<std::uint64_t>(sample_count);
        decoded_frame_cursor_ = frame_end;
        const std::uint64_t selected_start =
            std::max({frame_start, source_edit_plan_->start_frame(), minimum_decode_frame_});
        const std::uint64_t selected_end = std::min(frame_end, source_edit_plan_->end_frame());
        const std::size_t input_offset =
            selected_start < selected_end ? static_cast<std::size_t>(selected_start - frame_start)
                                          : 0;
        const std::size_t selected_count =
            selected_start < selected_end ? static_cast<std::size_t>(selected_end - selected_start)
                                          : 0;
        std::size_t input_consumed = 0;
        std::size_t buffered = 0;
        std::size_t capacity = 0;
        const auto flush = [&]() -> bool {
            if (buffered == 0) {
                return true;
            }
            apply_pending_effect_updates();
            const std::size_t produced =
                effect_chain_
                    ->process_interleaved(scratch, source_frames, buffered, channel_count_);
            publish_processed(scratch, source_frames, produced);
            buffered = 0;
            capacity = 0;
            return true;
        };
        const auto ensure_capacity = [&]() -> bool {
            if (buffered < capacity) {
                return true;
            }
            if (!flush()) {
                return false;
            }
            const std::size_t writable = wait_for_ring_space();
            if (writable == 0) {
                return false;
            }
            capacity = std::min(scratch_frames, writable);
            refresh_source_gain();
            return capacity > 0;
        };
        const auto consume_source_frame = [&](const float* input,
                                              std::uint64_t source_frame) -> bool {
            const SourceEditFrame edit = source_edit_plan_->frame_at(source_frame);
            if (edit.emitted) {
                if (!ensure_capacity()) {
                    return false;
                }
                const float gain = next_source_gain(source_frame);
                for (std::size_t channel = 0; channel < channel_count_; ++channel) {
                    const float filtered = low_cut_filter_->process_sample(input[channel], channel);
                    scratch[buffered * channel_count_ + channel] = filtered * gain * edit.amplitude;
                }
                source_frames[buffered] = source_frame;
                ++buffered;
            }
            pending_gap_frames_ += edit.gap_after_frames;
            while (pending_gap_frames_ > 0) {
                if (!ensure_capacity()) {
                    return false;
                }
                const std::size_t gap = static_cast<std::size_t>(
                    std::min<std::uint64_t>(pending_gap_frames_, capacity - buffered)
                );
                std::fill_n(scratch + buffered * channel_count_, gap * channel_count_, 0.0F);
                std::fill_n(source_frames + buffered, gap, kNoSourceFrame);
                buffered += gap;
                pending_gap_frames_ -= gap;
            }
            return true;
        };
        if (spectral_repair_stream_ != nullptr) {
            spectral_input_.resize(selected_count * channel_count_);
            for (std::size_t frame = 0; frame < selected_count; ++frame) {
                for (std::size_t channel = 0; channel < channel_count_; ++channel) {
                    spectral_input_[frame * channel_count_ + channel] =
                        planes[channel][input_offset + frame];
                }
            }
            spectral_repair_stream_
                ->push_interleaved(spectral_input_.data(), selected_count, selected_start);
            while (true) {
                const std::size_t repaired = spectral_repair_stream_->drain_interleaved(
                    spectral_scratch_.data(),
                    spectral_source_frames_.data(),
                    spectral_source_frames_.size()
                );
                if (repaired == 0) {
                    break;
                }
                for (std::size_t frame = 0; frame < repaired; ++frame) {
                    if (!consume_source_frame(
                            spectral_scratch_.data() + frame * channel_count_,
                            spectral_source_frames_[frame]
                        )) {
                        return false;
                    }
                }
            }
        } else if (
            options_.fixed_adjustment && channel_count_ == 2 && !low_cut_filter_->enabled()
            && source_edit_plan_->unchanged_inside_trim()
        ) {
            const float gain = adjustment_->gain_amplitude();
            while (input_consumed < selected_count) {
                if (!ensure_capacity()) {
                    return false;
                }
                const auto count = std::min(selected_count - input_consumed, capacity - buffered);
                const auto offset = input_offset + input_consumed;
                auto* destination = scratch + buffered * 2;
                for (std::size_t frame = 0; frame < count; ++frame) {
                    destination[frame * 2] = planes[0][offset + frame] * gain;
                    destination[frame * 2 + 1] = planes[1][offset + frame] * gain;
                    source_frames[buffered + frame] = selected_start + input_consumed + frame;
                }
                buffered += count;
                input_consumed += count;
            }
        } else {
            while (input_consumed < selected_count) {
                const std::uint64_t source_frame = selected_start + input_consumed;
                std::array<float, 2> input{};
                for (std::size_t channel = 0; channel < channel_count_; ++channel) {
                    input[channel] = planes[channel][input_offset + input_consumed];
                }
                if (!consume_source_frame(input.data(), source_frame)) {
                    return false;
                }
                ++input_consumed;
            }
        }
        if (frame_end >= source_edit_plan_->end_frame() && spectral_repair_stream_ != nullptr) {
            spectral_repair_stream_->finish();
            while (true) {
                const std::size_t repaired = spectral_repair_stream_->drain_interleaved(
                    spectral_scratch_.data(),
                    spectral_source_frames_.data(),
                    spectral_source_frames_.size()
                );
                if (repaired == 0) {
                    break;
                }
                for (std::size_t frame = 0; frame < repaired; ++frame) {
                    if (!consume_source_frame(
                            spectral_scratch_.data() + frame * channel_count_,
                            spectral_source_frames_[frame]
                        )) {
                        return false;
                    }
                }
            }
        }
        if (!flush()) {
            return false;
        }
        return frame_end >= source_edit_plan_->end_frame()
               && finish_effect_chain(scratch, source_frames, scratch_frames);
    }

    bool drain_resampler_and_feed(
        float* scratch,
        std::uint64_t* source_frames,
        std::size_t scratch_frames
    ) {
        while (true) {
            const int output_samples = swr_get_out_samples(swr_.get(), 0);
            if (output_samples <= 0) {
                return false;
            }
            uint8_t* output_data[2] = {nullptr};
            int output_linesize = 0;
            const int allocation_result = av_samples_alloc(
                output_data,
                &output_linesize,
                static_cast<int>(channel_count_),
                output_samples,
                AV_SAMPLE_FMT_FLTP,
                0
            );
            if (allocation_result < 0) {
                fail("cannot allocate resampler drain output: " + av_error_text(allocation_result));
            }
            const int sample_count =
                swr_convert(swr_.get(), output_data, output_samples, nullptr, 0);
            if (sample_count < 0) {
                av_freep(&output_data[0]);
                fail("cannot drain resampler output: " + av_error_text(sample_count));
            }
            if (sample_count == 0) {
                av_freep(&output_data[0]);
                return false;
            }
            const float* const* planes = reinterpret_cast<const float* const*>(output_data);
            const bool reached_end = feed_resampled(
                planes,
                static_cast<std::size_t>(sample_count),
                scratch,
                source_frames,
                scratch_frames
            );
            av_freep(&output_data[0]);
            if (reached_end) {
                return true;
            }
        }
    }

    void prepare_aac_window_prefix() {
        check_original_prefix_clock_ = false;
        const auto* stream = format_.get()->streams[stream_index_];
        const auto rate = codec_->sample_rate;
        if (codec_->profile != AV_PROFILE_AAC_LOW || rate <= 0 || frame_->sample_rate != rate
            || frame_->format != AV_SAMPLE_FMT_FLTP || codec_->sample_fmt != AV_SAMPLE_FMT_FLTP
            || (frame_->ch_layout.nb_channels != 1 && frame_->ch_layout.nb_channels != 2)
            || frame_->ch_layout.nb_channels != codec_->ch_layout.nb_channels
            || frame_->best_effort_timestamp == AV_NOPTS_VALUE
            || frame_->best_effort_timestamp != audio_start_time(format_.get(), stream))
            return;
        // The decoder has still processed every packet, starting at its
        // priming packets. We only skip its unneeded resampler input. Count
        // actual decoded samples and re-enter at a phase-aligned preroll.
        const auto grid = static_cast<std::uint64_t>(1000 / std::gcd(rate, 1000));
        const auto anchor = window_preroll_millis(adjustment_->trim_start_millis(), grid);
        original_prefix_samples_ = anchor * static_cast<std::uint64_t>(rate) / 1000;
        if (original_prefix_samples_ != 0) {
            decoded_frame_cursor_ = anchor * (kCanonicalSampleRate / 1000);
            decode_cursor_initialized_ = true;
        }
    }

    bool decode_and_feed(float* scratch, std::uint64_t* source_frames, std::size_t scratch_frames) {
        while (avcodec_receive_frame(codec_.get(), frame_.get()) == 0) {
            if (check_original_prefix_clock_)
                prepare_aac_window_prefix();
            int input_samples = frame_->nb_samples;
            auto* input = const_cast<const uint8_t**>(frame_->extended_data);
            std::array<const uint8_t*, 2> cropped;
            if (original_prefix_samples_ != 0) {
                if (original_prefix_samples_ >= static_cast<std::uint64_t>(input_samples)) {
                    original_prefix_samples_ -= static_cast<std::uint64_t>(input_samples);
                    av_frame_unref(frame_.get());
                    continue;
                }
                const auto offset =
                    static_cast<std::size_t>(original_prefix_samples_) * sizeof(float);
                input_samples -= static_cast<int>(original_prefix_samples_);
                original_prefix_samples_ = 0;
                cropped[0] = input[0] + offset;
                cropped[1] = codec_->ch_layout.nb_channels == 2 ? input[1] + offset : nullptr;
                input = cropped.data();
            }
            // Upsampling (e.g. 24 kHz TTS -> 48 kHz) needs MORE output
            // samples than input frames; sizing by the input count overflows
            // the buffer and corrupts the heap. swr_get_out_samples returns
            // the exact output count including internal resampler delay.
            const int output_samples = swr_get_out_samples(swr_.get(), input_samples);
            uint8_t* output_data[2] = {nullptr};
            int output_linesize = 0;
            const int allocation_result = av_samples_alloc(
                output_data,
                &output_linesize,
                static_cast<int>(channel_count_),
                output_samples,
                AV_SAMPLE_FMT_FLTP,
                0
            );
            if (allocation_result < 0) {
                fail("cannot allocate resampler output: " + av_error_text(allocation_result));
            }
            const int sample_count =
                swr_convert(swr_.get(), output_data, output_samples, input, input_samples);
            if (sample_count > 0) {
                const float* const* planes = reinterpret_cast<const float* const*>(output_data);
                if (!decode_cursor_initialized_
                    && frame_->best_effort_timestamp != AV_NOPTS_VALUE) {
                    const AVStream* stream = format_.get()->streams[stream_index_];
                    const std::int64_t rescaled = av_rescale_q(
                        frame_->best_effort_timestamp - audio_start_time(format_.get(), stream),
                        stream->time_base,
                        AVRational{1, kCanonicalSampleRate}
                    );
                    if (rescaled >= 0) {
                        decoded_frame_cursor_ = static_cast<std::uint64_t>(rescaled);
                    }
                }
                decode_cursor_initialized_ = true;
                if (feed_resampled(
                        planes,
                        static_cast<std::size_t>(sample_count),
                        scratch,
                        source_frames,
                        scratch_frames
                    )) {
                    av_freep(&output_data[0]);
                    av_frame_unref(frame_.get());
                    return true;
                }
            }
            av_freep(&output_data[0]);
        }
        av_frame_unref(frame_.get());
        return false;
    }

    void producer_loop() {
        try {
            effect_chain_ = std::make_unique<EffectProcessingChain>(
                *adjustment_,
                kCanonicalSampleRate,
                channel_count_,
                effect_mask_plan_.get(),
                options_.fixed_adjustment
            );
            if (!perform_seek(adjustment_->trim_start_millis(), true)) {
                stopped_.store(true, std::memory_order_release);
                return;
            }
        } catch (...) {
            stopped_.store(true, std::memory_order_release);
            return;
        }
        std::vector<float> scratch(4096 * channel_count_);
        std::vector<std::uint64_t> source_frames(4096, kNoSourceFrame);
        while (true) {
            {
                std::unique_lock<std::mutex> lock(control_mutex_);
                control_cv_.wait(lock, [this] { return !paused_ || stopped_ || seek_requested_; });
                if (stopped_) {
                    return;
                }
                if (seek_requested_) {
                    const auto target = pending_seek_millis_.load(std::memory_order_relaxed);
                    const auto generation =
                        requested_seek_generation_.load(std::memory_order_relaxed);
                    seek_requested_ = false;
                    lock.unlock();
                    if (perform_seek(target)) {
                        // A successful seek after end-of-stream restarts decoding.
                        ended_.store(false, std::memory_order_release);
                    }
                    completed_seek_generation_.store(generation, std::memory_order_release);
                    continue;
                }
            }

            if (ended_.load(std::memory_order_acquire)) {
                std::this_thread::sleep_for(std::chrono::milliseconds(2));
                continue;
            }

            const int read_result = av_read_frame(format_.get(), packet_.get());
            if (read_result == AVERROR_EOF) {
                avcodec_send_packet(codec_.get(), nullptr);
                bool reached_end = decode_and_feed(
                    scratch.data(),
                    source_frames.data(),
                    scratch.size() / channel_count_
                );
                if (!reached_end) {
                    reached_end = drain_resampler_and_feed(
                        scratch.data(),
                        source_frames.data(),
                        scratch.size() / channel_count_
                    );
                }
                // Authored source time uses whole milliseconds. A container
                // duration such as 61.596750 s rounds up by 12 canonical
                // frames. Feed only that known fractional rounding tail
                // through the same edit/effect path (including terminal gaps).
                // Larger short reads remain errors in the offline renderers.
                const auto end_frame = source_edit_plan_->end_frame();
                if (!reached_end && end_frame == duration_millis_ * kCanonicalSampleRate / 1000U
                    && decoded_frame_cursor_ < end_frame
                    && decoded_frame_cursor_ + 1 >= source_duration_frames_
                    && end_frame - decoded_frame_cursor_ <= kCanonicalSampleRate / 1000U) {
                    std::array<float, kCanonicalSampleRate / 1000U> silence{};
                    const float* planes[] = {silence.data(), silence.data()};
                    reached_end = feed_resampled(
                        planes,
                        static_cast<std::size_t>(end_frame - decoded_frame_cursor_),
                        scratch.data(),
                        source_frames.data(),
                        scratch.size() / channel_count_
                    );
                }
                const bool finished = reached_end
                                      || finish_effect_chain(
                                          scratch.data(),
                                          source_frames.data(),
                                          scratch.size() / channel_count_
                                      );
                av_packet_unref(packet_.get());
                if (finished) {
                    ended_.store(true, std::memory_order_release);
                }
                continue;
            }
            if (read_result < 0) {
                av_packet_unref(packet_.get());
                continue;
            }
            if (packet_->stream_index == stream_index_) {
                if (avcodec_send_packet(codec_.get(), packet_.get()) == 0) {
                    if (decode_and_feed(
                            scratch.data(),
                            source_frames.data(),
                            scratch.size() / channel_count_
                        )) {
                        ended_.store(true, std::memory_order_release);
                    }
                }
            }
            av_packet_unref(packet_.get());
        }
    }

    std::string path_;
    PlaybackPipelineOptions options_;
    const bool low_latency_device_;
    FormatContext format_;
    int stream_index_ = 0;
    std::uint64_t duration_millis_ = 0;
    std::uint64_t source_duration_frames_ = 0;
    std::uint32_t channel_count_ = 1;
    std::unique_ptr<AVCodecContext, DecoderContextDeleter> codec_;
    std::unique_ptr<SwrContext, SwrDeleter> swr_;
    std::unique_ptr<AVPacket, PacketDeleter> packet_;
    std::unique_ptr<AVFrame, FrameDeleter> frame_;
    std::unique_ptr<PlaybackFrameRing> ring_;
    std::unique_ptr<PreparedAdjustment> adjustment_;
    std::unique_ptr<SourceEditPlan> source_edit_plan_;
    std::unique_ptr<EffectMaskPlan> effect_mask_plan_;
    std::unique_ptr<LowCutFilter> low_cut_filter_;
    std::unique_ptr<SpectralRepairStream> spectral_repair_stream_;
    std::vector<float> spectral_input_;
    std::vector<float> spectral_scratch_;
    std::vector<std::uint64_t> spectral_source_frames_;
    std::unique_ptr<EffectProcessingChain> effect_chain_;
    std::unique_ptr<OutputLimiter> output_limiter_;
    std::unique_ptr<OutputGuard> output_guard_;
    std::unique_ptr<LoudnessMeter> loudness_meter_;
    std::uint64_t decoded_frame_cursor_ = 0;
    bool decode_cursor_initialized_ = false;
    std::uint64_t minimum_decode_frame_ = 0;
    std::uint64_t minimum_publish_source_frame_ = 0;
    std::uint64_t pending_gap_frames_ = 0;
    std::uint64_t freeze_capture_source_millis_ = 100;
    bool freeze_node_active_ = false;
    bool initial_freeze_enabled_ = false;
    bool pre_roll_discarding_ = false;
    bool original_window_decode_from_start_ = false;
    bool check_original_prefix_clock_ = false;
    std::uint64_t original_prefix_samples_ = 0;
    std::uint64_t offline_frames_to_discard_ = 0;
    std::atomic<float> requested_gain_{1.0F};
    float source_gain_ = 1.0F;
    float gain_target_ = 1.0F;
    float gain_step_ = 0.0F;
    unsigned gain_ramp_remaining_ = 0;
    std::unique_ptr<SourceGainTrace> gain_trace_;
    std::atomic<SourceGainTrace*> active_gain_trace_{nullptr};
    std::mutex effect_mutex_;
    ParametricEqualizerAdjustment pending_equalizer_;
    bool equalizer_update_pending_ = false;
    RestorationAdjustment pending_restoration_;
    bool restoration_update_pending_ = false;
    DeHumAdjustment pending_de_hum_;
    bool de_hum_update_pending_ = false;
    DeClickAdjustment pending_de_click_;
    bool de_click_update_pending_ = false;
    ChannelRepairAdjustment pending_channel_repair_;
    bool channel_repair_update_pending_ = false;
    CompressorAdjustment pending_compressor_;
    bool compressor_update_pending_ = false;
    ReverbAdjustment pending_reverb_;
    bool reverb_update_pending_ = false;
    SpaceAdjustment pending_space_;
    bool space_update_pending_ = false;
    CreativeVfxAdjustment pending_creative_vfx_;
    bool creative_vfx_update_pending_ = false;
    LimiterAdjustment pending_limiter_;
    bool limiter_update_pending_ = false;
    std::atomic<float> momentary_lufs_{-70.0F};
    std::atomic<float> output_peak_dbfs_{-70.0F};
    std::atomic<float> gain_reduction_decibels_{0.0F};
    std::atomic<float> limiter_reduction_decibels_{0.0F};

    std::thread thread_;
    std::mutex control_mutex_;
    std::condition_variable control_cv_;
    std::atomic<bool> paused_{false};
    std::atomic<bool> stopped_{false};
    bool seek_requested_ = false;
    std::atomic<std::uint64_t> pending_seek_millis_{0};
    std::atomic<std::uint64_t> requested_seek_generation_{0};
    std::atomic<std::uint64_t> completed_seek_generation_{0};
    std::atomic<std::uint64_t> consumed_seek_generation_{std::numeric_limits<std::uint64_t>::max()};
    std::atomic<std::size_t> device_queue_limit_{kInitialDeviceQueueFrames};
    // The device reader owns the reserve policy. The producer observes its limit.
    std::size_t normal_device_queue_frames_ = kInitialDeviceQueueFrames;
    unsigned refilled_device_reads_ = 0;
    std::atomic<std::uint64_t> read_gate_{0};

    std::atomic<bool> ended_{false};
    std::atomic<std::uint64_t> position_source_frame_{0};
};

PlaybackSession::PlaybackSession(
    const std::string& path,
    PlaybackAdjustment adjustment,
    PlaybackPipelineOptions options
) : PlaybackSession(std::make_unique<Impl>(path, adjustment, options)) {}

PlaybackSession::PlaybackSession(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {
    impl_->start();
}

std::unique_ptr<PlaybackSession>
PlaybackSession::open_original_window(const std::string& path, std::uint64_t first_frame) {
    auto impl = std::make_unique<Impl>(
        path,
        PlaybackAdjustment{},
        PlaybackPipelineOptions{
            .apply_output_guard = false,
            .collect_metering = false,
            .offline_buffering = true,
            .fixed_adjustment = true
        },
        first_frame
    );
    if (!impl->ready_for_output())
        return nullptr;
    return std::unique_ptr<PlaybackSession>(new PlaybackSession(std::move(impl)));
}

PlaybackSession::~PlaybackSession() = default;

std::size_t PlaybackSession::read(float* output, std::size_t max_frames) {
    return impl_->read(output, max_frames);
}

std::size_t
PlaybackSession::read(float* output, std::size_t max_frames, std::uint64_t* first_source_frame) {
    return impl_->read(output, max_frames, first_source_frame);
}

std::size_t PlaybackSession::read_for_render(float* output, std::size_t max_frames) {
    return impl_->read_for_render(output, max_frames);
}

void PlaybackSession::pause() {
    impl_->pause();
}
void PlaybackSession::resume() {
    impl_->resume();
}
void PlaybackSession::stop() {
    impl_->stop();
}
void PlaybackSession::seek(std::uint64_t millis) {
    impl_->seek(millis);
}
void PlaybackSession::request_seek(std::uint64_t millis) {
    impl_->request_seek(millis);
}
bool PlaybackSession::update_source_gain(int centibels) {
    return impl_->update_source_gain(centibels);
}
bool PlaybackSession::begin_source_gain_observation() {
    return impl_->begin_source_gain_observation();
}
SourceGainObservation PlaybackSession::finish_source_gain_observation() {
    return impl_->finish_source_gain_observation();
}
void PlaybackSession::update_equalizer(ParametricEqualizerAdjustment adjustment) {
    impl_->update_equalizer(adjustment);
}
void PlaybackSession::update_restoration(RestorationAdjustment adjustment) {
    impl_->update_restoration(adjustment);
}
void PlaybackSession::update_de_hum(DeHumAdjustment adjustment) {
    impl_->update_de_hum(adjustment);
}
void PlaybackSession::update_de_click(DeClickAdjustment adjustment) {
    impl_->update_de_click(adjustment);
}
void PlaybackSession::update_channel_repair(ChannelRepairAdjustment adjustment) {
    impl_->update_channel_repair(adjustment);
}
void PlaybackSession::update_compressor(CompressorAdjustment adjustment) {
    impl_->update_compressor(adjustment);
}
void PlaybackSession::update_reverb(ReverbAdjustment adjustment) {
    impl_->update_reverb(adjustment);
}
void PlaybackSession::update_space(const SpaceAdjustment& adjustment) {
    impl_->update_space(adjustment);
}
void PlaybackSession::update_creative_vfx(CreativeVfxAdjustment adjustment) {
    impl_->update_creative_vfx(adjustment);
}
void PlaybackSession::update_limiter(LimiterAdjustment adjustment) {
    impl_->update_limiter(adjustment);
}

bool PlaybackSession::is_paused() const {
    return impl_->is_paused();
}
bool PlaybackSession::is_stopped() const {
    return impl_->is_stopped();
}
bool PlaybackSession::is_ended() const {
    return impl_->is_ended();
}
std::uint64_t PlaybackSession::position_millis() const {
    return impl_->position_millis();
}
std::uint64_t PlaybackSession::duration_millis() const {
    return impl_->duration_millis();
}
std::uint64_t PlaybackSession::output_frame_count() const {
    return impl_->output_frame_count();
}
std::uint32_t PlaybackSession::sample_rate() const {
    return impl_->sample_rate();
}
std::uint32_t PlaybackSession::channel_count() const {
    return impl_->channel_count();
}
std::size_t PlaybackSession::buffered_frames() const {
    return impl_->buffered_frames();
}
PlaybackMeterSnapshot PlaybackSession::meter_snapshot() const {
    return impl_->meter_snapshot();
}

} // namespace echo::audio
