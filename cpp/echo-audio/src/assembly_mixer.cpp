#include "echo/audio/assembly_mixer.hpp"
#include "assembly_insert_chain.hpp"
#include "echo/audio/output_limiter.hpp"
#include "echo/audio/playback.hpp"
#include "prepared_pcm_reader.hpp"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <limits>
#include <numbers>
#include <ranges>
#include <span>
#include <thread>
#include <utility>
#include <vector>

namespace echo::audio {
namespace {
constexpr std::uint32_t kSampleRate = 48000;
constexpr std::uint16_t kChannels = 2;
std::uint64_t frames_from_millis(std::uint64_t millis) {
    if (millis > std::numeric_limits<std::uint64_t>::max() / kSampleRate) {
        throw std::invalid_argument("assembly time exceeds the supported range");
    }
    return millis * kSampleRate / 1'000U;
}

float gain_amplitude(std::int16_t centibels) {
    return std::pow(10.0F, static_cast<float>(centibels) / 2'000.0F);
}

void validate_volume_automation(const AssemblyVolumeAutomation& automation) {
    const auto& points = automation.points;
    if (points.size() > kMaximumVolumeAutomationPoints)
        throw std::invalid_argument("assembly volume automation has too many points");
    for (std::size_t i = 0; i < points.size(); ++i) {
        const auto& point = points[i];
        if (point.timeline_millis > kMaximumAssemblyDurationMillis
            || point.gain_centibels < kMinimumVolumeAutomationCentibels
            || point.gain_centibels > kMaximumVolumeAutomationCentibels
            || (i > 0 && points[i - 1].timeline_millis >= point.timeline_millis))
            throw std::invalid_argument("assembly volume automation point is invalid");
    }
}

// Seed each block from absolute project time so seeks and bounded exports
// evaluate the same curve. Linear dB interpolation is geometric in amplitude.
class VolumeRamp {
  public:
    VolumeRamp(const AssemblyVolumeAutomation& lane, std::uint64_t frame) : frame_(frame) {
        if (!lane.enabled || lane.points.empty())
            return;
        points_ = lane.points;
        next_ = static_cast<std::size_t>(
            std::upper_bound(
                points_.begin(),
                points_.end(),
                frame_,
                [](std::uint64_t time, const AssemblyVolumePoint& point) {
                    return time < frames_from_millis(point.timeline_millis);
                }
            )
            - points_.begin()
        );
        seed_segment();
    }

    float next() {
        if (points_.empty())
            return 1.0F;
        if (frame_ == end_frame_) {
            ++next_;
            seed_segment();
        }
        const float value = static_cast<float>(amplitude_);
        amplitude_ *= ratio_;
        ++frame_;
        return value;
    }

  private:
    void seed_segment() {
        ratio_ = 1.0;
        if (next_ == points_.size()) {
            end_frame_ = std::numeric_limits<std::uint64_t>::max();
            amplitude_ = gain_amplitude(points_.back().gain_centibels);
            return;
        }
        const auto& right = points_[next_];
        end_frame_ = frames_from_millis(right.timeline_millis);
        if (next_ == 0) {
            amplitude_ = gain_amplitude(right.gain_centibels);
            return;
        }
        const auto& left = points_[next_ - 1];
        const auto start_frame = frames_from_millis(left.timeline_millis);
        const double slope = static_cast<double>(right.gain_centibels - left.gain_centibels)
                             / static_cast<double>(end_frame_ - start_frame);
        const double centibels =
            left.gain_centibels + slope * static_cast<double>(frame_ - start_frame);
        amplitude_ = std::pow(10.0, centibels / 2'000.0);
        ratio_ = std::pow(10.0, slope / 2'000.0);
    }

    std::span<const AssemblyVolumePoint> points_;
    std::size_t next_ = 0;
    std::uint64_t frame_;
    std::uint64_t end_frame_ = 0;
    double amplitude_ = 1.0;
    double ratio_ = 1.0;
};

float fade_amplitude(AssemblyFadeCurve curve, float progress) {
    const float x = std::clamp(progress, 0.0F, 1.0F);
    switch (curve) {
    case AssemblyFadeCurve::Linear:
        return x;
    case AssemblyFadeCurve::Smooth:
        return x * x * (3.0F - 2.0F * x);
    case AssemblyFadeCurve::EqualPower:
        return std::sin(x * std::numbers::pi_v<float> * 0.5F);
    }
    throw std::invalid_argument("assembly fade curve is invalid");
}

void apply_pan(float& left, float& right, std::int16_t pan_percent) {
    const float pan = static_cast<float>(pan_percent) / 100.0F;
    if (pan < 0.0F) {
        right *= 1.0F + pan;
    } else {
        left *= 1.0F - pan;
    }
}

bool cancelled(const OfflineRenderCallbacks& callbacks) {
    return callbacks.cancelled && callbacks.cancelled();
}

struct ClipState {
    const AssemblyClipSource* clip = nullptr;
    std::uint64_t timeline_start_frame = 0;
    std::uint64_t timeline_end_frame = 0;
    std::uint64_t source_start_frame = 0;
    std::uint64_t fade_in_frames = 0;
    std::uint64_t fade_out_frames = 0;
    float gain = 1.0F;
    std::unique_ptr<PreparedPcmReader> prepared;
    std::unique_ptr<PlaybackSession> session;
};

std::vector<ClipState> prepare_clip_states(const AssemblyMixPlan& plan) {
    if (plan.tracks.empty() || plan.tracks.size() > kMaximumAssemblyTracks) {
        throw std::invalid_argument("assembly track count exceeds the mixer capacity");
    }
    std::vector<ClipState> states;
    for (const auto& track : plan.tracks) {
        if (track.gain_centibels < -2'400 || track.gain_centibels > 1'200
            || track.pan_percent < -100 || track.pan_percent > 100) {
            throw std::invalid_argument("assembly track mix is outside the supported range");
        }
        for (const auto& clip : track.clips) {
            if (clip.path.empty() || clip.source_end_millis <= clip.source_start_millis
                || clip.gain_centibels < -2'400 || clip.gain_centibels > 1'200
                || clip.pan_percent < -100 || clip.pan_percent > 100) {
                throw std::invalid_argument("assembly clip is invalid");
            }
            const std::uint64_t duration = clip.source_end_millis - clip.source_start_millis;
            if (duration > kMaximumAssemblyDurationMillis || clip.fade_in_millis > duration
                || clip.fade_out_millis > duration - clip.fade_in_millis
                || clip.timeline_start_millis > kMaximumAssemblyDurationMillis - duration) {
                throw std::invalid_argument("assembly clip duration or fades are invalid");
            }
            const auto& points = clip.gain_envelope;
            if (points.size() > 2048)
                throw std::invalid_argument("too many gain envelope points");
            for (std::size_t i = 0; i < points.size(); ++i) {
                if (points[i].gain_centibels < -9600 || points[i].gain_centibels > 1200
                    || points[i].source_millis
                           > std::numeric_limits<std::uint64_t>::max() / kSampleRate
                    || (i > 0 && points[i - 1].source_millis >= points[i].source_millis))
                    throw std::invalid_argument("invalid gain envelope point");
            }
            ClipState state;
            state.clip = &clip;
            state.timeline_start_frame = frames_from_millis(clip.timeline_start_millis);
            state.timeline_end_frame = state.timeline_start_frame + frames_from_millis(duration);
            state.source_start_frame = frames_from_millis(clip.source_start_millis);
            state.fade_in_frames = frames_from_millis(clip.fade_in_millis);
            state.fade_out_frames = frames_from_millis(clip.fade_out_millis);
            state.gain = gain_amplitude(clip.gain_centibels);
            states.push_back(std::move(state));
        }
    }
    if (states.empty() || states.size() > kMaximumAssemblyClips) {
        throw std::invalid_argument("assembly clip count is outside the supported range");
    }
    return states;
}

std::size_t read_exact(
    PlaybackSession& session,
    float* output,
    std::size_t frames,
    const OfflineRenderCallbacks& callbacks
) {
    std::size_t received = 0;
    while (received < frames) {
        if (cancelled(callbacks)) {
            session.stop();
            throw OfflineRenderCancelled();
        }
        const std::size_t read = session.read(output + received * kChannels, frames - received);
        if (read == 0) {
            if (session.is_ended() && session.buffered_frames() == 0) {
                break;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
            continue;
        }
        received += read;
    }
    return received;
}

bool mix_clip(
    ClipState& state,
    std::uint64_t cursor_frame,
    std::size_t frame_count,
    std::vector<float>& mix,
    std::vector<float>& scratch,
    const OfflineRenderCallbacks& callbacks
) {
    if (state.clip->muted || cursor_frame >= state.timeline_end_frame
        || cursor_frame + frame_count <= state.timeline_start_frame) {
        return false;
    }
    if (cancelled(callbacks))
        throw OfflineRenderCancelled();
    const std::uint64_t overlap_start = std::max(cursor_frame, state.timeline_start_frame);
    const std::uint64_t overlap_end =
        std::min(cursor_frame + static_cast<std::uint64_t>(frame_count), state.timeline_end_frame);
    const auto overlap_frames = static_cast<std::size_t>(overlap_end - overlap_start);
    if (!state.prepared && !state.session) {
        const std::uint64_t clip_offset_frames = overlap_start - state.timeline_start_frame;
        const std::uint64_t source_frame = state.source_start_frame + clip_offset_frames;
        state.prepared =
            PreparedPcmReader::open(state.clip->path, state.clip->preparing_source, callbacks);
        if (state.prepared) {
            state.prepared->seek(source_frame);
        } else {
            if (state.clip->preparing_source)
                throw std::runtime_error("invalid private prepared source");
            state.session = std::make_unique<PlaybackSession>(
                state.clip->path,
                PlaybackAdjustment{},
                PlaybackPipelineOptions{.apply_output_guard = false, .collect_metering = false}
            );
            state.session->seek(source_frame * 1'000U / kSampleRate);
        }
    }
    scratch.assign(overlap_frames * kChannels, 0.0F);
    const std::size_t received =
        state.prepared ? state.prepared->read(scratch, callbacks)
                       : read_exact(*state.session, scratch.data(), overlap_frames, callbacks);
    if (received != overlap_frames) {
        throw std::runtime_error("prepared assembly source ended before its clip range");
    }
    const std::size_t mix_offset = static_cast<std::size_t>(overlap_start - cursor_frame);
    const std::uint64_t clip_duration = state.timeline_end_frame - state.timeline_start_frame;
    for (std::size_t frame = 0; frame < overlap_frames; ++frame) {
        const std::uint64_t clip_frame = overlap_start - state.timeline_start_frame + frame;
        float fade = 1.0F;
        if (state.fade_in_frames > 0 && clip_frame < state.fade_in_frames) {
            fade *= fade_amplitude(
                state.clip->fade_in_curve,
                static_cast<float>(clip_frame) / static_cast<float>(state.fade_in_frames)
            );
        }
        const std::uint64_t remaining = clip_duration - clip_frame;
        if (state.fade_out_frames > 0 && remaining <= state.fade_out_frames) {
            fade *= fade_amplitude(
                state.clip->fade_out_curve,
                static_cast<float>(remaining) / static_cast<float>(state.fade_out_frames)
            );
        }
        if (state.clip->gain_envelope_enabled && !state.clip->gain_envelope.empty()) {
            const auto& points = state.clip->gain_envelope;
            const double source_millis =
                static_cast<double>(state.source_start_frame + clip_frame) / 48.0;
            const auto upper = std::upper_bound(
                points.begin(),
                points.end(),
                source_millis,
                [](double time, const AssemblyGainPoint& point) {
                    return time < static_cast<double>(point.source_millis);
                }
            );
            double gain = 0;
            if (upper == points.begin())
                gain = points.front().gain_centibels;
            else if (upper == points.end())
                gain = points.back().gain_centibels;
            else {
                const auto& a = *(upper - 1);
                const auto& b = *upper;
                const double t = (source_millis - static_cast<double>(a.source_millis))
                                 / static_cast<double>(b.source_millis - a.source_millis);
                gain = a.gain_centibels + t * (b.gain_centibels - a.gain_centibels);
            }
            fade *= static_cast<float>(std::pow(10.0, gain / 2000.0));
        }
        float left = scratch[frame * kChannels] * state.gain * fade;
        float right = scratch[frame * kChannels + 1] * state.gain * fade;
        apply_pan(left, right, state.clip->pan_percent);
        mix[(mix_offset + frame) * kChannels] += left;
        mix[(mix_offset + frame) * kChannels + 1] += right;
    }
    if (overlap_end == state.timeline_end_frame) {
        state.session.reset();
        state.prepared.reset();
    }
    return true;
}

struct MixRamp {
    float current = 1, target = 1;
    std::size_t remaining = 0;
    void set(float value) {
        if (target == value)
            return;
        target = value;
        remaining = 480;
    }
    float next() {
        if (remaining) {
            current += (target - current) / static_cast<float>(remaining--);
        }
        return current;
    }
    void reset() {
        current = target;
        remaining = 0;
    }
};

} // namespace
AssemblyMixControls assembly_mix_controls(const AssemblyMixPlan& plan) {
    AssemblyMixControls controls;
    controls.track_count = plan.tracks.size();
    controls.master_gain_centibels = plan.master_gain_centibels;
    for (std::size_t i = 0; i < std::min(plan.tracks.size(), controls.tracks.size()); ++i) {
        const auto& track = plan.tracks[i];
        controls.tracks[i] = {track.gain_centibels, track.pan_percent, track.muted, track.solo};
        for (const auto& send : track.sends) {
            if (send.bus_index < kMaximumAssemblyBuses)
                controls.tracks[i].send_gain_centibels[send.bus_index] = send.gain_centibels;
        }
    }
    controls.bus_count = plan.buses.size();
    for (std::size_t i = 0; i < std::min(plan.buses.size(), controls.buses.size()); ++i) {
        const auto& bus = plan.buses[i];
        controls.buses[i] = {bus.gain_centibels, bus.pan_percent, bus.muted};
    }
    return controls;
}
bool valid_assembly_mix_controls(
    const AssemblyMixControls& controls,
    std::size_t track_count,
    std::size_t bus_count
) {
    if (track_count == 0 || track_count > controls.tracks.size()
        || bus_count > controls.buses.size() || controls.bus_count != bus_count
        || controls.track_count != track_count || controls.master_gain_centibels < -2400
        || controls.master_gain_centibels > 1200)
        return false;
    for (std::size_t i = 0; i < track_count; ++i) {
        const auto& track = controls.tracks[i];
        if (track.gain_centibels < -2400 || track.gain_centibels > 1200 || track.pan_percent < -100
            || track.pan_percent > 100)
            return false;
        for (const auto gain : track.send_gain_centibels) {
            if (gain < -6000 || gain > 0)
                return false;
        }
    }
    for (std::size_t i = 0; i < bus_count; ++i) {
        const auto& bus = controls.buses[i];
        if (bus.gain_centibels < -2400 || bus.gain_centibels > 1200 || bus.pan_percent < -100
            || bus.pan_percent > 100)
            return false;
    }
    return true;
}
class AssemblyMixer::Impl {
  public:
    explicit Impl(AssemblyMixPlan value) :
        plan_(std::move(value)), limiter_(
                                     {.enabled = plan_.limiter_enabled,
                                      .ceiling_centibels = plan_.limiter_ceiling_centibels,
                                      .release_millis = plan_.limiter_release_millis},
                                     kSampleRate
                                 ) {
        const auto& plan = plan_;
        if (plan.master_gain_centibels < -2'400 || plan.master_gain_centibels > 1'200
            || plan.limiter_ceiling_centibels < -600 || plan.limiter_ceiling_centibels > 0
            || plan.limiter_release_millis < 20 || plan.limiter_release_millis > 1'000) {
            throw std::invalid_argument("assembly master mix is outside the supported range");
        }
        states_ = prepare_clip_states(plan);
        if (plan.buses.size() > kMaximumAssemblyBuses)
            throw std::invalid_argument("assembly bus count exceeds the mixer capacity");
        if (plan.render_bus_index && *plan.render_bus_index >= plan.buses.size())
            throw std::invalid_argument("assembly export bus is outside the mixer");
        std::uint32_t track_warmup = 0;
        for (const auto& track : plan.tracks) {
            validate_volume_automation(track.volume_automation);
            if (track.inserts.size() > kMaximumAssemblyInserts
                || (track.output_bus_index && *track.output_bus_index >= plan.buses.size()))
                throw std::invalid_argument("assembly track route or insert count is invalid");
            std::array<bool, kMaximumAssemblyBuses> sent{};
            for (const auto& send : track.sends) {
                if (send.bus_index >= plan.buses.size() || sent[send.bus_index]
                    || track.output_bus_index == send.bus_index || send.gain_centibels < -6000
                    || send.gain_centibels > 0)
                    throw std::invalid_argument("assembly send is invalid");
                sent[send.bus_index] = true;
            }
            track_inserts_.emplace_back(track.inserts, kSampleRate, kChannels);
            track_warmup = std::max(track_warmup, track_inserts_.back().warmup_millis());
        }
        std::uint32_t bus_warmup = 0;
        for (const auto& bus : plan.buses) {
            validate_volume_automation(bus.volume_automation);
            if (bus.inserts.size() > kMaximumAssemblyInserts)
                throw std::invalid_argument("assembly bus has too many inserts");
            bus_inserts_.emplace_back(bus.inserts, kSampleRate, kChannels);
            bus_warmup = std::max(bus_warmup, bus_inserts_.back().warmup_millis());
            bus_mix_.emplace_back();
            bus_mix_.back().reserve(AssemblyMixer::block_frames * kChannels);
        }
        warmup_frames_ =
            frames_from_millis(std::min(kMaximumAssemblyWarmupMillis, track_warmup + bus_warmup));
        const std::uint64_t project_frames =
            std::ranges::max(states_ | std::views::transform(&ClipState::timeline_end_frame));
        if (plan.render_start_millis > kMaximumAssemblyDurationMillis
            || plan.render_end_millis > kMaximumAssemblyDurationMillis)
            throw std::invalid_argument("assembly preview window is outside the supported range");
        start_ = frames_from_millis(plan.render_start_millis);
        end_ = plan.render_end_millis == 0
                   ? project_frames
                   : std::min(project_frames, frames_from_millis(plan.render_end_millis));
        if (start_ >= end_)
            throw std::invalid_argument("assembly preview window is empty");

        mix_.reserve(AssemblyMixer::block_frames * kChannels);
        scratch_.reserve(AssemblyMixer::block_frames * kChannels);
        track_mix_.reserve(AssemblyMixer::block_frames * kChannels);
        if (!update_mix(assembly_mix_controls(plan_)))
            throw std::invalid_argument("assembly mix controls are outside the supported range");
        seek(0);
    }
    bool update_mix(const AssemblyMixControls& controls) {
        if (!valid_assembly_mix_controls(controls, plan_.tracks.size(), plan_.buses.size()))
            return false;
        bool solo = false;
        for (std::size_t i = 0; i < controls.track_count; ++i)
            solo = solo || controls.tracks[i].solo;
        for (std::size_t i = 0; i < controls.track_count; ++i) {
            const auto& track = controls.tracks[i];
            float left =
                !track.muted && (!solo || track.solo) ? gain_amplitude(track.gain_centibels) : 0;
            float right = left;
            apply_pan(left, right, track.pan_percent);
            left_[i].set(left);
            right_[i].set(right);
            for (const auto& send : plan_.tracks[i].sends)
                send_gains_[i][send.bus_index].set(
                    gain_amplitude(track.send_gain_centibels[send.bus_index])
                );
        }
        for (std::size_t i = 0; i < controls.bus_count; ++i) {
            const auto& bus = controls.buses[i];
            float left = bus.muted ? 0.0F : gain_amplitude(bus.gain_centibels);
            float right = left;
            apply_pan(left, right, bus.pan_percent);
            bus_left_[i].set(left);
            bus_right_[i].set(right);
        }
        master_.set(gain_amplitude(controls.master_gain_centibels));
        return true;
    }
    void reset_ramps() {
        for (auto& ramp : left_)
            ramp.reset();
        for (auto& ramp : right_)
            ramp.reset();
        for (auto& ramp : bus_left_)
            ramp.reset();
        for (auto& ramp : bus_right_)
            ramp.reset();
        for (auto& gains : send_gains_)
            for (auto& ramp : gains)
                ramp.reset();
        master_.reset();
    }
    template <bool CollectTrackPeaks>
    std::span<const float> next(const OfflineRenderCallbacks& callbacks) {
        if (cancelled(callbacks))
            throw OfflineRenderCancelled();
        if (cursor_ == end_)
            return {};
        if (needs_warmup_) {
            const auto target = cursor_;
            if (plan_.keep_window_history)
                cursor_ = start_;
            cursor_ -= std::min(cursor_, warmup_frames_);
            // Render the preceding context without exposing it to the device or file.
            while (cursor_ < target) {
                const auto frames = static_cast<std::size_t>(
                    std::min<std::uint64_t>(AssemblyMixer::block_frames, target - cursor_)
                );
                mix_block<false>(frames, callbacks);
            }
            needs_warmup_ = false;
        }
        const auto frames = static_cast<std::size_t>(
            std::min<std::uint64_t>(AssemblyMixer::block_frames, end_ - cursor_)
        );
        mix_block<CollectTrackPeaks>(frames, callbacks);
        return mix_;
    }
    template <bool CollectTrackPeaks>
    void mix_block(std::size_t frames, const OfflineRenderCallbacks& callbacks) {
        mix_.assign(frames * kChannels, 0.0F);
        for (auto& inputs : bus_mix_)
            inputs.assign(frames * kChannels, 0.0F);
        peaks_ = {};
        auto remaining_clips = std::span(states_);
        for (std::size_t track = 0; track < plan_.tracks.size(); ++track) {
            if (cancelled(callbacks))
                throw OfflineRenderCancelled();
            const auto& route = plan_.tracks[track];
            const auto clips = remaining_clips.first(route.clips.size());
            remaining_clips = remaining_clips.subspan(clips.size());
            const bool silent = left_[track].current == 0 && left_[track].target == 0
                                && right_[track].current == 0 && right_[track].target == 0;
            track_mix_.assign(frames * kChannels, 0.0F);
            bool mixed_input = false;
            for (auto& state : clips) {
                if (silent) {
                    // Reopening at the current source offset prevents stale audio on unmute.
                    state.prepared.reset();
                    state.session.reset();
                } else {
                    mixed_input |=
                        mix_clip(state, cursor_, frames, track_mix_, scratch_, callbacks);
                }
            }
            if constexpr (!CollectTrackPeaks) {
                // With no input, inserts, sends or unsettled faders, this strip
                // has neither audible samples nor state to advance.
                if (!mixed_input && route.inserts.empty() && route.sends.empty()
                    && left_[track].remaining == 0 && right_[track].remaining == 0)
                    continue;
            }
            track_inserts_[track].process(track_mix_.data(), frames, kChannels);
            auto* output = route.output_bus_index   ? &bus_mix_[*route.output_bus_index]
                           : plan_.render_bus_index ? nullptr
                                                    : &mix_;
            float left_peak = 0, right_peak = 0;
            VolumeRamp volume(route.volume_automation, cursor_);
            for (std::size_t frame = 0; frame < frames; ++frame) {
                const float automated = volume.next();
                const float left = track_mix_[frame * 2] * (left_[track].next() * automated);
                const float right = track_mix_[frame * 2 + 1] * (right_[track].next() * automated);
                if (output) {
                    (*output)[frame * 2] += left;
                    (*output)[frame * 2 + 1] += right;
                }
                track_mix_[frame * 2] = left;
                track_mix_[frame * 2 + 1] = right;
                if constexpr (CollectTrackPeaks) {
                    left_peak = std::max(left_peak, std::abs(left));
                    right_peak = std::max(right_peak, std::abs(right));
                }
            }
            if constexpr (CollectTrackPeaks)
                peaks_[track] = {
                    20 * std::log10(std::max(left_peak, 0.00031622777F)),
                    20 * std::log10(std::max(right_peak, 0.00031622777F))
                };
            for (const auto& send : route.sends) {
                auto& target = bus_mix_[send.bus_index];
                auto& gain = send_gains_[track][send.bus_index];
                for (std::size_t frame = 0; frame < frames; ++frame) {
                    const float level = gain.next();
                    target[frame * 2] += track_mix_[frame * 2] * level;
                    target[frame * 2 + 1] += track_mix_[frame * 2 + 1] * level;
                }
            }
        }
        for (std::size_t bus = 0; bus < bus_mix_.size(); ++bus) {
            if (plan_.render_bus_index && bus != *plan_.render_bus_index)
                continue;
            auto& inputs = bus_mix_[bus];
            bus_inserts_[bus].process(inputs.data(), frames, kChannels);
            VolumeRamp volume(plan_.buses[bus].volume_automation, cursor_);
            for (std::size_t frame = 0; frame < frames; ++frame) {
                const float automated = volume.next();
                // Combine the control coefficients before multiplying samples
                // to preserve the neutral lane's mix rounding.
                mix_[frame * 2] += inputs[frame * 2] * (bus_left_[bus].next() * automated);
                mix_[frame * 2 + 1] += inputs[frame * 2 + 1] * (bus_right_[bus].next() * automated);
            }
        }
        for (std::size_t frame = 0; frame < frames; ++frame) {
            const float gain = master_.next();
            mix_[frame * 2] *= gain;
            mix_[frame * 2 + 1] *= gain;
        }
        limiter_.process_interleaved(mix_.data(), frames, kChannels);
        cursor_ += frames;
    }
    void seek(std::uint64_t millis) {
        const auto bounded = std::min(millis, (end_ - start_) / 48);
        cursor_ = start_ + bounded * 48;
        for (auto& state : states_) {
            state.session.reset();
            state.prepared.reset();
        }
        limiter_.reset();
        for (auto& chain : track_inserts_)
            chain.reset();
        for (auto& chain : bus_inserts_)
            chain.reset();
        needs_warmup_ =
            (cursor_ > 0 && warmup_frames_ > 0) || (plan_.keep_window_history && cursor_ > start_);
        reset_ramps();
        peaks_ = {};
    }
    AssemblyMixPlan plan_;
    std::vector<ClipState> states_;
    OutputLimiter limiter_;
    std::uint64_t start_ = 0, end_ = 0, cursor_ = 0;
    std::vector<float> mix_, scratch_, track_mix_;
    std::vector<std::vector<float>> bus_mix_;
    std::vector<AssemblyInsertChain> track_inserts_, bus_inserts_;
    std::uint64_t warmup_frames_ = 0;
    bool needs_warmup_ = false;
    std::array<MixRamp, kMaximumAssemblyTracks> left_, right_;
    std::array<MixRamp, kMaximumAssemblyBuses> bus_left_, bus_right_;
    std::array<std::array<MixRamp, kMaximumAssemblyBuses>, kMaximumAssemblyTracks> send_gains_;
    MixRamp master_;
    AssemblyTrackPeaks peaks_;
};
AssemblyMixer::AssemblyMixer(AssemblyMixPlan plan) :
    impl_(std::make_unique<Impl>(std::move(plan))) {}
AssemblyMixer::~AssemblyMixer() = default;
std::span<const float>
AssemblyMixer::next(const OfflineRenderCallbacks& callbacks, bool collect_track_peaks) {
    return collect_track_peaks ? impl_->next<true>(callbacks) : impl_->next<false>(callbacks);
}
void AssemblyMixer::seek(std::uint64_t millis) {
    impl_->seek(millis);
}
bool AssemblyMixer::update_mix(const AssemblyMixControls& controls) {
    return impl_->update_mix(controls);
}
AssemblyTrackPeaks AssemblyMixer::track_peaks() const {
    return impl_->peaks_;
}
std::uint64_t AssemblyMixer::frame_count() const {
    return impl_->end_ - impl_->start_;
}
std::uint64_t AssemblyMixer::position_frames() const {
    return impl_->cursor_ - impl_->start_;
}
float AssemblyMixer::limiter_reduction_decibels() const {
    return impl_->limiter_.gain_reduction_decibels();
}
} // namespace echo::audio
