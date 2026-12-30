#include "echo/audio/assembly_playback.hpp"
#include "assembly_dynamics_trace.hpp"
#include "assembly_fader_trace.hpp"
#include "assembly_loudness_monitor.hpp"
#include "echo/audio/assembly_mixer.hpp"
#include "echo/audio/loudness_meter.hpp"
#include "echo/audio/output_guard.hpp"
#include "playback_frame_ring.hpp"
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <thread>
#include <utility>

#if defined(__APPLE__)
#include <pthread.h>
#endif

namespace echo::audio {
namespace {
constexpr std::uint64_t kClosed = std::uint64_t{1} << 63;
constexpr std::uint64_t kReaders = ~kClosed;
constexpr std::size_t kMinDeviceReserve = 2048;
constexpr std::size_t kInitialDeviceReserve = 4096;
constexpr std::size_t kPreparingDeviceReserve = 10240;
constexpr std::size_t kNominalDeviceBlock = 512;
// The ring can stay below its refill limit after a handoff at a partial block.
constexpr std::size_t kProgramMeterReserve = 2 * kNominalDeviceBlock;
constexpr unsigned kRecoveredReads = 6;

std::size_t preferred_device_queue(std::size_t quantum, std::size_t device_block) {
    return std::min(
        AssemblyPlaybackSession::capacity_frames,
        std::max({kMinDeviceReserve, 2 * quantum, quantum + 2 * device_block, 3 * device_block})
    );
}

} // namespace

bool use_short_assembly_device_blocks(const AssemblyMixPlan& plan, bool guard) {
    if (!guard || (plan.limiter_enabled && plan.limiter_ceiling_centibels <= -5))
        return true;
    // Live inserts must respond on device blocks even when the project limiter
    // is off. The preview-only guard still protects every produced block.
    const auto has_live_dynamics = [](const auto& strip) {
        return std::ranges::any_of(strip.inserts, [](const auto& insert) {
            if (!insert.enabled)
                return false;
            if (std::holds_alternative<AssemblyDynamicEq>(insert.settings))
                return true;
            const auto* sidechain = std::get_if<AssemblySidechainCompressor>(&insert.settings);
            return sidechain && sidechain->key_track_index.has_value();
        });
    };
    return std::ranges::any_of(plan.tracks, has_live_dynamics)
           || std::ranges::any_of(plan.buses, has_live_dynamics);
}
class AssemblyPlaybackSession::Impl {
    struct QueuedDynamics {
        AssemblyDynamicsEdit edit;
        std::int64_t submitted_micros;
    };
    struct DynamicsMeterHistory {
        struct Snapshot {
            std::uint64_t end_frame;
            AssemblyDynamicsMeters meters;
        };
        // At most one snapshot per device block is needed while the output ring is full.
        std::array<Snapshot, capacity_frames / AssemblyMixer::device_block_frames + 8> snapshots{};
        std::size_t count = 0;
        std::mutex mutex;
    };
    struct ColdTrace {
        // Probe only. Publication is append-only so snapshots can run during playback.
        std::array<AssemblyColdBlock, 1536> blocks{};
        std::atomic<std::size_t> published{0};

        void append(const AssemblyColdBlock& block) {
            const auto i = published.load(std::memory_order_relaxed);
            if (i < blocks.size()) {
                blocks[i] = block;
                published.store(i + 1, std::memory_order_release);
            }
        }
    };

  public:
    Impl(
        AssemblyMixPlan plan,
        bool guard,
        std::uint64_t start_millis,
        Mode mode,
        std::shared_ptr<const std::atomic_bool> preparing_sources,
        int loudness_target,
        float audition_gain,
        bool trace_cold_start
    ) :
        track_count_(plan.tracks.size()), bus_count_(plan.buses.size()),
        applied_mix_(assembly_mix_controls(plan)), device_(mode != Mode::Buffered),
        short_blocks_(device_ && use_short_assembly_device_blocks(plan, guard)),
        mixer_(std::move(plan), short_blocks_), quantum_(mixer_.output_block_frames()),
        frames_(mixer_.frame_count()), ring_(capacity_frames, 2), guard_(48000), meter_(48000, 2),
        program_meter_(
            valid_loudness_target(loudness_target) ? loudness_target : kAssemblyLoudnessOff
        ),
        audition_gain_(audition_gain), use_guard_(guard), standby_(mode == Mode::StandbyDevice),
        preparing_sources_(std::move(preparing_sources)),
        normal_device_queue_(preferred_device_queue(quantum_, kNominalDeviceBlock)),
        device_queue_limit_(normal_device_queue_),
        cold_trace_(trace_cold_start ? std::make_unique<ColdTrace>() : nullptr) {
        if (mixer_.has_dynamics())
            dynamics_history_ = std::make_unique<DynamicsMeterHistory>();
        if (start_millis > 0) {
            mixer_.seek(start_millis);
            position_.store(mixer_.position_frames());
        }
        if (device_ && mode != Mode::StandbyDevice)
            seek_preroll_frames_.store(
                std::min<std::uint64_t>(
                    std::max(normal_device_queue_, kInitialDeviceReserve),
                    frames_ - position_.load()
                )
            );
        thread_ = std::jthread([this] { produce(); });
    }
    ~Impl() {
        stop();
    }
    std::size_t read(
        float* output,
        std::size_t budget,
        std::optional<std::uint64_t> first_frame = std::nullopt,
        std::size_t lookahead = 0
    ) {
        if (stopped_.load() || failed_.load() || paused_.load())
            return 0;
        auto gate = gate_.load();
        while ((gate & kClosed) == 0) {
            if ((gate & kReaders) == kReaders)
                return 0;
            if (gate_.compare_exchange_weak(gate, gate + 1))
                break;
        }
        if (gate & kClosed)
            return 0;
        const auto device_block = std::min(budget, capacity_frames);
        if (device_) {
            const auto preferred = preferred_device_queue(quantum_, device_block);
            if (preferred > normal_device_queue_) {
                normal_device_queue_ = preferred;
                refilled_reads_ = 0;
                if (preferred > device_queue_limit_.load(std::memory_order_relaxed))
                    device_queue_limit_.store(preferred, std::memory_order_relaxed);
            }
        }
        bool released_preroll = false;
        if (const auto preroll = seek_preroll_frames_.load(); preroll > 0) {
            const auto needed =
                device_ ? std::max<std::uint64_t>(
                              preroll,
                              std::min<std::uint64_t>(device_block, frames_ - position_.load())
                          )
                        : preroll;
            if (ring_.available() < needed) {
                gate_.fetch_sub(1);
                return 0;
            }
            seek_preroll_frames_.store(0);
            refilled_reads_ = 0;
            under_buffer_pressure_ = false;
            released_preroll = true;
        }
        if (first_frame) {
            const auto next = position_.load();
            if (*first_frame < next || *first_frame >= frames_) {
                budget = 0;
            } else {
                const auto skipped = ring_.discard(static_cast<std::size_t>(*first_frame - next));
                position_.store(next + skipped);
                const auto remaining = frames_ - *first_frame;
                const auto read_count = std::min<std::uint64_t>(budget, remaining);
                const auto required =
                    read_count + std::min<std::uint64_t>(lookahead, remaining - read_count);
                if (standby_.load(std::memory_order_relaxed) && dynamics_history_) {
                    // After discarding to a non-block boundary, admit one full producer block.
                    alignment_reserve_.store(
                        std::min<std::uint64_t>(capacity_frames, required + quantum_ - 1),
                        std::memory_order_relaxed
                    );
                }
                budget = next + skipped == *first_frame && ring_.available() >= required
                             ? static_cast<std::size_t>(read_count)
                             : 0;
            }
        }
        if (device_ && !first_frame && !released_preroll && device_block && !ended_.load())
            observe_device_reserve(ring_.available(), device_block);
        std::uint64_t last = kNoSourceFrame;
        const auto count = ring_.read(output, budget, &last);
        const bool first_read =
            first_played_frame_.load(std::memory_order_relaxed) == kNoSourceFrame;
        if (last != kNoSourceFrame) {
            if (first_read)
                first_played_frame_.store(last + 1 - count, std::memory_order_relaxed);
            position_.store(last + 1);
        }
        if (gate_.fetch_sub(1) & kClosed) {
            std::fill_n(output, count * 2, 0.0F);
            return 0;
        }
        if (count != 0) {
            if (first_frame)
                standby_.store(false, std::memory_order_relaxed);
            apply_audition_gain(output, count, first_read);
            if (auto* trace = active_fader_trace_.load(std::memory_order_acquire))
                trace->device_read(output, count, last);
            if (auto* trace = active_dynamics_trace_.load(std::memory_order_acquire))
                trace->read(last + 1 - count, last);
        }
        return count;
    }
    void apply_audition_gain(float* audio, std::size_t frames, bool first_read) {
        const float target = audition_gain_.load(std::memory_order_relaxed);
        if (first_read) {
            current_audition_gain_ = goal_audition_gain_ = target;
            audition_ramp_frames_ = 0;
        } else if (target != goal_audition_gain_) {
            goal_audition_gain_ = target;
            audition_ramp_frames_ = 480;
            audition_gain_step_ =
                (target - current_audition_gain_) / static_cast<float>(audition_ramp_frames_);
        }
        if (target == 1.0F && audition_ramp_frames_ == 0)
            return;
        for (std::size_t frame = 0; frame < frames; ++frame) {
            if (audition_ramp_frames_)
                current_audition_gain_ =
                    --audition_ramp_frames_ ? current_audition_gain_ + audition_gain_step_ : target;
            audio[frame * 2] *= current_audition_gain_;
            audio[frame * 2 + 1] *= current_audition_gain_;
        }
    }
    bool valid_loudness_target(int target) const {
        return target >= kAssemblyLoudnessOff && target < static_cast<int>(bus_count_);
    }
    void monitor_loudness(int target, bool reset) {
        program_meter_.request(
            valid_loudness_target(target) ? target : kAssemblyLoudnessOff,
            reset
        );
    }
    void set_audition_gain(float amplitude) {
        audition_gain_.store(
            std::isfinite(amplitude) ? std::clamp(amplitude, 0.0F, 1.0F) : 1.0F,
            std::memory_order_relaxed
        );
    }
    std::optional<AssemblyLoudnessSnapshot> program_loudness() const {
        if (gate_.load(std::memory_order_relaxed) & kClosed)
            return std::nullopt;
        return program_meter_.snapshot(requested_.load(std::memory_order_relaxed));
    }
    void configure_program_meter(std::uint64_t epoch) {
        program_target_ = program_meter_.configure(epoch);
        mixer_.set_monitor_bus(
            program_target_ < 0 ? std::nullopt
                                : std::optional{static_cast<std::size_t>(program_target_)}
        );
    }
    void stop() {
        {
            std::lock_guard lock(control_);
            stopped_.store(true);
        }
        wake_.notify_one();
        if (thread_.joinable())
            thread_.join();
    }

    void observe_device_reserve(std::size_t buffered, std::size_t block) {
        const auto limit = device_queue_limit_.load(std::memory_order_relaxed);
        if (buffered < 2 * block) {
            // One late producer block may outlast several callbacks. Request
            // cushion once per drop in reserve so that delay does not compound.
            if (!under_buffer_pressure_)
                device_queue_limit_.store(
                    std::min(capacity_frames, limit + 2 * block),
                    std::memory_order_relaxed
                );
            under_buffer_pressure_ = true;
            refilled_reads_ = 0;
            return;
        }
        under_buffer_pressure_ = false;
        if (limit > normal_device_queue_) {
            if (buffered < limit - block) {
                refilled_reads_ = 0;
            } else if (++refilled_reads_ == kRecoveredReads) {
                device_queue_limit_.store(normal_device_queue_, std::memory_order_relaxed);
                refilled_reads_ = 0;
            }
        }
    }
    void seek(std::uint64_t millis) {
        std::lock_guard lock(control_);
        gate_.fetch_or(kClosed);
        pending_seek_ = std::min(millis, frames_ / 48);
        has_seek_ = true;
        requested_.fetch_add(1);
        wake_.notify_one();
    }
    bool update_mix(const AssemblyMixControls& controls) {
        if (!valid_assembly_mix_controls(controls, track_count_, bus_count_))
            return false;
        std::lock_guard lock(control_);
        if (stopped_.load() || failed_.load())
            return false;
        pending_mix_ = controls;
        wake_.notify_one();
        return true;
    }

    bool update_dynamics(const AssemblyDynamicsEdit& edit) {
        const auto submitted = AssemblyDynamicsTrace::micros();
        if (!mixer_.accepts_dynamics(edit))
            return false;
        std::lock_guard lock(control_);
        if (stopped_.load() || failed_.load())
            return false;
        auto existing = std::ranges::find_if(pending_dynamics_, [&](const auto& update) {
            return update.edit.address == edit.address;
        });
        if (existing == pending_dynamics_.end())
            pending_dynamics_.push_back({edit, submitted});
        else
            *existing = {edit, submitted};
        return true;
    }

    void apply_dynamics(std::vector<QueuedDynamics>& queued) {
        {
            std::lock_guard lock(control_);
            queued.swap(pending_dynamics_);
        }
        for (const auto& command : queued) {
            if (!mixer_.update_dynamics(command.edit))
                continue;
            if (auto* trace = active_dynamics_trace_.load(std::memory_order_acquire))
                trace->apply(
                    command.edit.address,
                    command.submitted_micros,
                    mixer_.mix_input_position_frames(),
                    ring_.available()
                );
        }
        queued.clear();
    }

    bool begin_dynamics_observation() {
        std::lock_guard lock(control_);
        if (dynamics_trace_)
            return false;
        dynamics_trace_ = std::make_unique<AssemblyDynamicsTrace>();
        active_dynamics_trace_.store(dynamics_trace_.get(), std::memory_order_release);
        return true;
    }

    std::vector<AssemblyDynamicsTiming> finish_dynamics_observation() {
        const auto* trace = active_dynamics_trace_.exchange(nullptr, std::memory_order_acq_rel);
        return trace ? trace->snapshot() : std::vector<AssemblyDynamicsTiming>{};
    }

    void publish_dynamics_meters(std::uint64_t end_frame) {
        if (!dynamics_history_)
            return;
        const auto meters = mixer_.dynamics_meters();
        std::lock_guard lock(dynamics_history_->mutex);
        auto& history = *dynamics_history_;
        history.snapshots[history.count % history.snapshots.size()] = {end_frame, meters};
        ++history.count;
    }

    [[nodiscard]] std::optional<float> dynamics_gain_db(AssemblyInsertAddress address) const {
        const auto [bus, strip, slot] = address;
        if (!dynamics_history_ || strip >= (bus ? bus_count_ : track_count_)
            || slot >= kMaximumAssemblyInserts || gate_.load(std::memory_order_relaxed) & kClosed)
            return std::nullopt;
        std::lock_guard lock(dynamics_history_->mutex);
        const auto cursor = position_.load(std::memory_order_relaxed);
        const auto& history = *dynamics_history_;
        const auto count = std::min(history.count, history.snapshots.size());
        for (std::size_t previous = 0; previous < count; ++previous) {
            const auto& sample =
                history.snapshots[(history.count - 1 - previous) % history.snapshots.size()];
            if (sample.end_frame <= cursor)
                return bus ? sample.meters.buses[strip][slot] : sample.meters.tracks[strip][slot];
        }
        return std::nullopt;
    }

    bool begin_fader_observation(std::size_t track, std::size_t bus) {
        std::lock_guard lock(control_);
        if (fader_trace_ || track >= track_count_ || bus >= bus_count_)
            return false;
        fader_trace_ = std::make_unique<AssemblyFaderTrace>(track, bus, applied_mix_);
        active_fader_trace_.store(fader_trace_.get(), std::memory_order_release);
        return true;
    }

    AssemblyFaderObservation finish_fader_observation() {
        const auto* trace = active_fader_trace_.exchange(nullptr, std::memory_order_acq_rel);
        return trace ? trace->snapshot() : AssemblyFaderObservation{};
    }

    void apply_mix() {
        std::optional<AssemblyMixControls> next;
        {
            std::lock_guard lock(control_);
            next = std::exchange(pending_mix_, std::nullopt);
            if (next)
                applied_mix_ = *next;
        }
        if (next)
            mixer_.update_mix(*next);
    }
    bool reposition() {
        std::uint64_t target = 0, generation = 0;
        std::optional<AssemblyMixControls> mix_at_seek;
        {
            std::lock_guard lock(control_);
            if (!has_seek_)
                return false;
            target = pending_seek_;
            generation = requested_.load();
            has_seek_ = false;
            mix_at_seek = std::exchange(pending_mix_, std::nullopt);
            if (mix_at_seek)
                applied_mix_ = *mix_at_seek;
        }
        // The callback is excluded before resetting either ring index.
        while ((gate_.load() & kReaders) != 0 && !stopped_.load())
            std::this_thread::yield();
        if (stopped_.load())
            return true;
        ring_.reset();
        first_played_frame_.store(kNoSourceFrame, std::memory_order_relaxed);
        configure_program_meter(generation);
        if (dynamics_history_) {
            std::lock_guard history_lock(dynamics_history_->mutex);
            dynamics_history_->count = 0;
        }
        // A fader snapshot queued before this seek must take effect at the
        // destination, including the first block after reopening the gate.
        if (mix_at_seek)
            mixer_.update_mix(*mix_at_seek);
        mixer_.seek(target);
        guard_.reset();
        meter_.reset();
        std::lock_guard lock(control_);
        if (requested_.load() == generation) {
            position_.store(target * 48);
            // A live seek empties the ring. Rebuild its headroom before the
            // first callback can drain the destination, even if a first block
            // arrives early. Near the end, wait only for frames that exist.
            seek_preroll_frames_.store(
                std::min<std::uint64_t>(capacity_frames, frames_ - target * 48)
            );
            ended_.store(false);
            momentary_.store(-70);
            peak_.store(-70);
            reduction_.store(0);
            gate_.store(0);
        }
        return true;
    }
    void produce() {
#if defined(__APPLE__)
        // The device drains this queue on a fixed deadline. File preparation
        // and offline export keep their ordinary scheduling priority.
        if (device_)
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
        try {
            std::array<float, AssemblyMixer::block_frames * 2> output{};
            std::array<std::uint64_t, AssemblyMixer::block_frames> positions{};
            std::vector<QueuedDynamics> dynamics;
            while (!stopped_.load()) {
                AssemblyColdBlock timing;
                if (cold_trace_)
                    timing.begin_micros = AssemblyDynamicsTrace::micros();
                apply_mix();
                // A seek can arrive between reposition() and a source read.
                // Keep that read tied to the position it actually represents.
                const auto generation = requested_.load();
                if (reposition())
                    continue;
                if (program_meter_.changed())
                    configure_program_meter(generation);
                if (program_target_ != kAssemblyLoudnessOff) {
                    const auto played = position_.load(std::memory_order_acquire);
                    program_meter_.consume(
                        first_played_frame_.load(std::memory_order_relaxed),
                        played,
                        frames_,
                        !device_ || ended_.load() || paused_.load()
                            || ring_.available() >= kProgramMeterReserve
                    );
                }
                if (paused_.load() || ended_.load()) {
                    std::unique_lock lock(control_);
                    if (ended_.load() && program_meter_.awaiting_read()) {
                        wake_.wait_for(lock, std::chrono::milliseconds(5));
                        continue;
                    }
                    wake_.wait(lock, [this] {
                        return stopped_.load() || has_seek_ || pending_mix_.has_value()
                               || (!paused_.load() && !ended_.load());
                    });
                    continue;
                }
                auto writable = ring_.writable();
                const auto standby = standby_.load(std::memory_order_relaxed);
                if (device_ && (!standby || dynamics_history_)) {
                    auto limit = std::max(
                        device_queue_limit_.load(std::memory_order_relaxed),
                        seek_preroll_frames_.load(std::memory_order_relaxed)
                    );
                    if (standby) {
                        // Leave room to align without queueing a full ring of old insert values.
                        limit = std::max(
                            {limit,
                             kInitialDeviceReserve,
                             alignment_reserve_.load(std::memory_order_relaxed)}
                        );
                    } else if (
                        preparing_sources_ && preparing_sources_->load(std::memory_order_relaxed)
                    ) {
                        // Hold headroom while source preparation competes with playback.
                        limit = std::max(limit, kPreparingDeviceReserve);
                    }
                    const auto buffered = capacity_frames - writable;
                    writable = buffered < limit ? limit - buffered : 0;
                }
                const auto next_frames =
                    std::min<std::uint64_t>(quantum_, frames_ - mixer_.position_frames());
                if (writable < next_frames) {
                    std::unique_lock lock(control_);
                    wake_.wait_for(lock, std::chrono::milliseconds(2), [this] {
                        return stopped_.load() || has_seek_ || pending_mix_.has_value();
                    });
                    continue;
                }
                if (dynamics_history_)
                    apply_dynamics(dynamics);
                const auto first = mixer_.position_frames();
                if (auto* trace = active_fader_trace_.load(std::memory_order_acquire))
                    trace->process(
                        applied_mix_,
                        mixer_.mix_input_position_frames(),
                        ring_.available()
                    );
                std::span<const float> block;
                try {
                    if (cold_trace_) {
                        timing.first_frame = first;
                        timing.queued_frames = ring_.available();
                        timing.preparing = preparing_sources_
                                           && preparing_sources_->load(std::memory_order_relaxed);
                        timing.mix_micros = AssemblyDynamicsTrace::micros();
                    }
                    block = mixer_.next({
                        .cancelled =
                            [this, generation] {
                                return stopped_.load() || requested_.load() != generation;
                            },
                        .prepared_pcm_timing = cold_trace_ ? &timing.source : nullptr,
                    });
                    if (cold_trace_)
                        timing.mixed_micros = AssemblyDynamicsTrace::micros();
                } catch (const OfflineRenderCancelled&) {
                    continue;
                }
                if (stopped_.load() || requested_.load() != generation)
                    continue;
                if (block.empty()) {
                    ended_.store(true);
                    continue;
                }
                const auto count = block.size() / 2;
                if (program_target_ != kAssemblyLoudnessOff) {
                    const auto tap = program_target_ == kAssemblyLoudnessMaster
                                         ? block
                                         : mixer_.monitored_bus_samples();
                    program_meter_.append(first + count - tap.size() / 2, tap);
                }
                std::copy(block.begin(), block.end(), output.begin());
                if (use_guard_)
                    guard_.process_interleaved(output.data(), count, 2);
                meter_.process_interleaved(output.data(), count, 2);
                const auto meter = meter_.snapshot();
                momentary_.store(meter.momentary_lufs);
                peak_.store(meter.sample_peak_dbfs);
                reduction_.store(mixer_.limiter_reduction_decibels());
                const auto peaks = mixer_.track_peaks();
                for (std::size_t i = 0; i < track_count_; ++i) {
                    track_peaks_[i].left.store(peaks[i].left_dbfs);
                    track_peaks_[i].right.store(peaks[i].right_dbfs);
                }
                for (std::size_t i = 0; i < count; ++i)
                    positions[i] = first + i;
                // A concurrent seek closes reads immediately. Its producer-side
                // reset discards this block before reopening the gate.
                if (auto* trace = active_fader_trace_.load(std::memory_order_acquire))
                    trace->publish(first + count - 1);
                if (auto* trace = active_dynamics_trace_.load(std::memory_order_acquire))
                    trace->publish(first + count);
                publish_dynamics_meters(mixer_.mix_input_position_frames());
                ring_.write(output.data(), positions.data(), count);
                if (cold_trace_) {
                    timing.ready_micros = AssemblyDynamicsTrace::micros();
                    timing.frames = count;
                    cold_trace_->append(timing);
                }
            }
        } catch (const std::exception& error) {
            std::lock_guard lock(control_);
            error_ = error.what();
            failed_.store(true);
            ended_.store(true);
        }
    }
    const std::size_t track_count_;
    const std::size_t bus_count_;
    AssemblyMixControls applied_mix_;
    const bool device_;
    const bool short_blocks_;
    AssemblyMixer mixer_;
    const std::size_t quantum_;
    const std::uint64_t frames_;
    PlaybackFrameRing ring_;
    OutputGuard guard_;
    LoudnessMeter meter_;
    AssemblyLoudnessMonitor program_meter_;
    int program_target_ = kAssemblyLoudnessOff;
    std::atomic<std::uint64_t> first_played_frame_{kNoSourceFrame};
    std::atomic<float> audition_gain_;
    float current_audition_gain_ = 1.0F, goal_audition_gain_ = 1.0F, audition_gain_step_ = 0.0F;
    unsigned audition_ramp_frames_ = 0;
    bool use_guard_;
    std::atomic<bool> standby_;
    const std::shared_ptr<const std::atomic_bool> preparing_sources_;
    std::size_t normal_device_queue_;
    std::atomic<std::size_t> device_queue_limit_;
    std::atomic<std::size_t> alignment_reserve_{0};
    unsigned refilled_reads_ = 0;
    bool under_buffer_pressure_ = false;
    std::atomic<bool> stopped_{false}, paused_{false}, ended_{false}, failed_{false};
    std::atomic<std::uint64_t> gate_{0}, position_{0}, requested_{0};
    std::atomic<std::size_t> seek_preroll_frames_{0};
    std::atomic<float> momentary_{-70}, peak_{-70}, reduction_{0};
    mutable std::mutex control_;
    std::condition_variable wake_;
    bool has_seek_ = false;
    std::uint64_t pending_seek_ = 0;
    std::optional<AssemblyMixControls> pending_mix_;
    std::vector<QueuedDynamics> pending_dynamics_;
    std::unique_ptr<DynamicsMeterHistory> dynamics_history_;
    std::unique_ptr<AssemblyDynamicsTrace> dynamics_trace_;
    std::atomic<AssemblyDynamicsTrace*> active_dynamics_trace_{nullptr};
    std::unique_ptr<AssemblyFaderTrace> fader_trace_;
    std::atomic<AssemblyFaderTrace*> active_fader_trace_{nullptr};
    const std::unique_ptr<ColdTrace> cold_trace_;
    struct AtomicPeak {
        std::atomic<float> left{-70}, right{-70};
    };
    std::array<AtomicPeak, kMaximumAssemblyTracks> track_peaks_;
    std::string error_;
    std::jthread thread_;
};
AssemblyPlaybackSession::AssemblyPlaybackSession(
    AssemblyMixPlan plan,
    bool guard,
    std::uint64_t start_millis,
    Mode mode,
    std::shared_ptr<const std::atomic_bool> preparing_sources,
    int loudness_target,
    float audition_gain,
    bool trace_cold_start
) :
    impl_(
        std::make_unique<Impl>(
            std::move(plan),
            guard,
            start_millis,
            mode,
            std::move(preparing_sources),
            loudness_target,
            std::isfinite(audition_gain) ? std::clamp(audition_gain, 0.0F, 1.0F) : 1.0F,
            trace_cold_start
        )
    ) {}
AssemblyPlaybackSession::~AssemblyPlaybackSession() = default;
void AssemblyPlaybackSession::monitor_loudness(int target, bool reset) {
    impl_->monitor_loudness(target, reset);
}
std::optional<AssemblyLoudnessSnapshot> AssemblyPlaybackSession::program_loudness() const {
    return impl_->program_loudness();
}
std::vector<AssemblyColdBlock> AssemblyPlaybackSession::cold_playback_trace() const {
    const auto& trace = impl_->cold_trace_;
    if (!trace)
        return {};
    const auto end = trace->published.load(std::memory_order_acquire);
    return {trace->blocks.begin(), trace->blocks.begin() + end};
}
void AssemblyPlaybackSession::set_audition_gain(float amplitude) {
    impl_->set_audition_gain(amplitude);
}
std::size_t AssemblyPlaybackSession::read(float* output, std::size_t budget) {
    return impl_->read(output, budget);
}
std::size_t AssemblyPlaybackSession::read_aligned(
    float* output,
    std::size_t budget,
    std::uint64_t first_frame,
    std::size_t lookahead_frames
) {
    return impl_->read(output, budget, first_frame, lookahead_frames);
}
void AssemblyPlaybackSession::pause() {
    std::lock_guard lock(impl_->control_);
    impl_->paused_.store(true);
}
void AssemblyPlaybackSession::resume() {
    std::lock_guard lock(impl_->control_);
    impl_->paused_.store(false);
    impl_->wake_.notify_one();
}
void AssemblyPlaybackSession::stop() {
    impl_->stop();
}
void AssemblyPlaybackSession::seek(std::uint64_t millis) {
    impl_->seek(millis);
}
bool AssemblyPlaybackSession::update_mix(const AssemblyMixControls& controls) {
    return impl_->update_mix(controls);
}
bool AssemblyPlaybackSession::update_dynamics(const AssemblyDynamicsEdit& edit) {
    return impl_->update_dynamics(edit);
}
std::optional<float>
AssemblyPlaybackSession::dynamics_gain_db(AssemblyInsertAddress address) const {
    return impl_->dynamics_gain_db(address);
}
bool AssemblyPlaybackSession::begin_dynamics_observation() {
    return impl_->begin_dynamics_observation();
}
std::vector<AssemblyDynamicsTiming> AssemblyPlaybackSession::finish_dynamics_observation() {
    return impl_->finish_dynamics_observation();
}
bool AssemblyPlaybackSession::begin_fader_observation(std::size_t track, std::size_t bus) {
    return impl_->begin_fader_observation(track, bus);
}
AssemblyFaderObservation AssemblyPlaybackSession::finish_fader_observation() {
    return impl_->finish_fader_observation();
}
AssemblyTrackPeaks AssemblyPlaybackSession::track_peaks() const {
    AssemblyTrackPeaks result;
    for (std::size_t i = 0; i < impl_->track_count_; ++i)
        result[i] = {impl_->track_peaks_[i].left.load(), impl_->track_peaks_[i].right.load()};
    return result;
}
std::size_t AssemblyPlaybackSession::track_count() const {
    return impl_->track_count_;
}
bool AssemblyPlaybackSession::is_paused() const {
    return impl_->paused_.load();
}
bool AssemblyPlaybackSession::is_stopped() const {
    return impl_->stopped_.load();
}
bool AssemblyPlaybackSession::is_ended() const {
    return !(impl_->gate_.load() & kClosed) && impl_->ended_.load();
}
std::uint64_t AssemblyPlaybackSession::position_frames() const {
    return impl_->position_.load();
}
std::optional<std::uint64_t> AssemblyPlaybackSession::handoff_frame() const {
    if (impl_->gate_.load() & kClosed)
        return std::nullopt;
    return position_frames();
}
std::uint64_t AssemblyPlaybackSession::handoff_start_millis() const {
    std::lock_guard lock(impl_->control_);
    return (impl_->gate_.load() & kClosed) ? impl_->pending_seek_ : position_millis();
}
std::uint64_t AssemblyPlaybackSession::position_millis() const {
    return position_frames() / 48;
}
std::uint64_t AssemblyPlaybackSession::duration_millis() const {
    return impl_->frames_ / 48;
}
std::uint64_t AssemblyPlaybackSession::output_frame_count() const {
    return impl_->frames_;
}
std::uint32_t AssemblyPlaybackSession::sample_rate() const {
    return 48000;
}
std::uint32_t AssemblyPlaybackSession::channel_count() const {
    return 2;
}
std::size_t AssemblyPlaybackSession::buffered_frames() const {
    if (impl_->gate_.load() & kClosed)
        return 0;
    const auto buffered = impl_->ring_.available();
    return buffered >= impl_->seek_preroll_frames_.load() ? buffered : 0;
}
PlaybackMeterSnapshot AssemblyPlaybackSession::meter_snapshot() const {
    return {
        .momentary_lufs = impl_->momentary_.load(),
        .output_peak_dbfs = impl_->peak_.load(),
        .limiter_reduction_decibels = impl_->reduction_.load()
    };
}
std::string AssemblyPlaybackSession::error() const {
    std::lock_guard lock(impl_->control_);
    return impl_->error_;
}
} // namespace echo::audio
