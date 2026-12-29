#include "echo/audio/assembly_mixer.hpp"
#include "echo/audio/assembly_playback.hpp"
#include "echo/audio/audio_export.hpp"
#include "echo/audio/offline_assembly_wav_renderer.hpp"
#include "echo/audio/offline_wav_renderer.hpp"
#include "echo/audio/prepared_pcm_source.hpp"
#include <algorithm>
#include <array>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <span>
#include <string>
#include <thread>
#include <vector>
namespace {

class MemorySink final : public echo::audio::RenderByteSink {
  public:
    void write(std::span<const std::byte> bytes) override {
        if (cursor_ + bytes.size() > bytes_.size()) {
            bytes_.resize(cursor_ + bytes.size());
        }
        std::memcpy(bytes_.data() + cursor_, bytes.data(), bytes.size());
        cursor_ += bytes.size();
    }

    void seek(std::uint64_t offset) override {
        cursor_ = static_cast<std::size_t>(offset);
    }

    std::vector<std::byte> bytes_;
    std::size_t cursor_ = 0;
};

void append(std::string& target, const void* bytes, std::size_t size) {
    target.append(static_cast<const char*>(bytes), size);
}

std::string constant_wav(float amplitude) {
    constexpr std::uint32_t sample_rate = 48'000;
    constexpr std::uint16_t channels = 2;
    constexpr std::uint16_t bits = 16;
    constexpr std::uint32_t frames = sample_rate;
    constexpr std::uint32_t data_bytes = frames * channels * bits / 8U;
    std::string wav;
    append(wav, "RIFF", 4);
    const std::uint32_t riff_size = 36U + data_bytes;
    append(wav, &riff_size, 4);
    append(wav, "WAVEfmt ", 8);
    const std::uint32_t fmt_size = 16;
    const std::uint16_t format = 1;
    const std::uint32_t byte_rate = sample_rate * channels * bits / 8U;
    const std::uint16_t block_align = channels * bits / 8U;
    append(wav, &fmt_size, 4);
    append(wav, &format, 2);
    append(wav, &channels, 2);
    append(wav, &sample_rate, 4);
    append(wav, &byte_rate, 4);
    append(wav, &block_align, 2);
    append(wav, &bits, 2);
    append(wav, "data", 4);
    append(wav, &data_bytes, 4);
    const auto sample = static_cast<std::int16_t>(std::lrint(amplitude * 32'767.0F));
    for (std::uint32_t frame = 0; frame < frames; ++frame) {
        append(wav, &sample, 2);
        append(wav, &sample, 2);
    }
    return wav;
}

float pcm24(const std::vector<std::byte>& bytes, std::size_t frame, std::size_t channel) {
    const std::size_t offset = 44U + (frame * 2U + channel) * 3U;
    std::uint32_t raw = std::to_integer<std::uint32_t>(bytes[offset])
                        | (std::to_integer<std::uint32_t>(bytes[offset + 1]) << 8U)
                        | (std::to_integer<std::uint32_t>(bytes[offset + 2]) << 16U);
    if ((raw & 0x0080'0000U) != 0U) {
        raw |= 0xff00'0000U;
    }
    return static_cast<float>(static_cast<std::int32_t>(raw)) / 8'388'607.0F;
}

} // namespace

using namespace echo::audio;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
template <typename Predicate> void until(Predicate predicate) {
    const auto deadline = Clock::now() + 4s;
    while (!predicate()) {
        assert(Clock::now() < deadline);
        std::this_thread::sleep_for(1ms);
    }
}
void parity(const AssemblyMixPlan& plan) {
    MemorySink sink;
    const auto rendered = OfflineAssemblyWavRenderer::render(plan, sink);
    AssemblyPlaybackSession stream(plan, false);
    std::vector<float> output;
    std::array<float, 2048> buffer{};
    std::size_t iteration = 0;
    const auto deadline = Clock::now() + 4s;
    while (!stream.is_ended() || stream.buffered_frames()) {
        assert(Clock::now() < deadline && stream.error().empty());
        const auto count = stream.read(buffer.data(), iteration++ % 2 ? 137 : 1024);
        output.insert(
            output.end(),
            buffer.begin(),
            buffer.begin() + static_cast<std::ptrdiff_t>(count * 2)
        );
        if (!count)
            std::this_thread::sleep_for(1ms);
    }
    assert(output.size() == rendered.frame_count * 2);
    for (std::size_t frame = 0; frame < rendered.frame_count; ++frame)
        for (std::size_t channel = 0; channel < 2; ++channel)
            assert(
                std::abs(output[frame * 2 + channel] - pcm24(sink.bytes_, frame, channel))
                < 0.000001F
            );
    assert(stream.position_millis() == stream.duration_millis());
}

void growing_pcm(const std::filesystem::path& root) {
    constexpr std::size_t header_bytes = 44;
    constexpr std::size_t pcm_frame_bytes = 6;
    const auto input_path = root / "two-levels.wav";
    {
        auto input = constant_wav(0.25F);
        const auto split = header_bytes + (input.size() - header_bytes) / 2;
        input.replace(split, std::string::npos, constant_wav(-0.5F), split);
        std::ofstream(input_path, std::ios::binary) << input;
    }
    MemorySink pcm;
    OfflineWavRenderer::prepare_mix_source(input_path.string(), {}, pcm, 0);
    const auto full_path = root / "prepared.wav";
    {
        std::ofstream full(full_path, std::ios::binary);
        full.write(
            reinterpret_cast<const char*>(pcm.bytes_.data()),
            static_cast<std::streamsize>(pcm.bytes_.size())
        );
    }
    AssemblyMixPlan complete;
    complete.limiter_enabled = false;
    complete.tracks = {AssemblyTrackMix{
        .clips = {{
            .path = full_path.string(),
            .source_end_millis = 1000,
        }}
    }};
    AssemblyMixer reference(complete);

    const auto staging_path = root / "growing.wav";
    auto source = std::make_shared<PreparedPcmSource>(staging_path.string());
    auto growing = complete;
    auto& clip = growing.tracks[0].clips[0];
    clip.path = staging_path.string();
    clip.preparing_source = source;
    std::ofstream out(staging_path, std::ios::binary);
    std::size_t written = 0;
    const auto publish = [&](std::size_t frames) {
        const auto end = header_bytes + frames * pcm_frame_bytes;
        out.write(
            reinterpret_cast<const char*>(pcm.bytes_.data() + written),
            static_cast<std::streamsize>(end - written)
        );
        out.flush();
        assert(out.good());
        written = end;
        source->publish_bytes(end);
    };

    {
        // The first read fills only the end of a mixer block, leaving a
        // short prefix in the stream's read-ahead buffer before more arrives.
        constexpr auto lead_millis = (AssemblyMixer::block_frames - 128) / 48;
        constexpr auto prefix_frames = AssemblyMixer::block_frames - lead_millis * 48;
        auto staged_plan = growing;
        auto expected_plan = complete;
        staged_plan.tracks[0].clips[0].timeline_start_millis = lead_millis;
        expected_plan.tracks[0].clips[0].timeline_start_millis = lead_millis;
        AssemblyMixer staged(staged_plan);
        AssemblyMixer expected(expected_plan);
        const auto compare_block = [&] {
            const auto actual = staged.next();
            const auto reference_block = expected.next();
            assert(
                std::equal(
                    actual.begin(),
                    actual.end(),
                    reference_block.begin(),
                    reference_block.end()
                )
            );
        };
        publish(prefix_frames + 40);
        compare_block();
        publish(prefix_frames + AssemblyMixer::block_frames + 8);
        compare_block();
    }

    AssemblyPlaybackSession playback(growing, false);
    std::array<float, 512> buffer{};
    const auto compare = [&](std::uint64_t at) {
        until([&] { return playback.buffered_frames() >= buffer.size() / 2; });
        assert(playback.error().empty());
        assert(playback.position_millis() == at);
        assert(playback.read(buffer.data(), buffer.size() / 2) == buffer.size() / 2);
        reference.seek(at);
        const auto expected = reference.next();
        assert(std::equal(buffer.begin(), buffer.end(), expected.begin()));
    };
    publish(8192);
    compare(0);
    constexpr auto seek_target = 400;
    playback.seek(seek_target);
    until([&] { return playback.position_millis() == seek_target; });
    assert(!playback.is_ended() && playback.buffered_frames() == 0);
    assert(playback.read(buffer.data(), buffer.size() / 2) == 0);
    constexpr auto window_begin = header_bytes + seek_target * 48 * pcm_frame_bytes;
    auto window_end = window_begin;
    const auto extend_window = [&](std::size_t end_frame) {
        const auto end = header_bytes + end_frame * pcm_frame_bytes;
        out.seekp(static_cast<std::streamoff>(window_end));
        out.write(
            reinterpret_cast<const char*>(pcm.bytes_.data() + window_end),
            static_cast<std::streamsize>(end - window_end)
        );
        out.flush();
        assert(out.good());
        source->publish_window(window_begin, end);
        window_end = end;
        out.seekp(static_cast<std::streamoff>(written));
    };
    // Let the producer get several blocks into the late window, then stall
    // its source. The louder second half proves that earlier blocks arrived.
    extend_window(620 * 48);
    until([&] { return playback.meter_snapshot().output_peak_dbfs > -9; });
    assert(playback.buffered_frames() == 0 && playback.read(buffer.data(), buffer.size() / 2) == 0);
    assert(playback.position_frames() == seek_target * 48);

    // Once resumed, there is enough contiguous PCM to cover a 320 ms stall
    // without consuming beyond the published window.
    constexpr auto capacity = AssemblyPlaybackSession::capacity_frames;
    extend_window(seek_target * 48 + capacity);
    until([&] { return playback.buffered_frames() == capacity; });
    reference.seek(seek_target);
    std::array<float, AssemblyMixer::block_frames * 2> block{};
    for (std::size_t remaining = 320 * 48; remaining > 0;) {
        const auto frames = std::min(remaining, AssemblyMixer::block_frames);
        assert(playback.read(block.data(), frames) == frames);
        const auto actual = std::span(block).first(frames * 2);
        const auto expected = reference.next();
        assert(std::equal(actual.begin(), actual.end(), expected.begin()));
        remaining -= frames;
    }
    assert(playback.position_frames() == (seek_target + 320) * 48);
    // A backward seek still cannot cross the hole before the late window.
    playback.seek(380);
    until([&] { return playback.position_millis() == 380; });
    assert(playback.buffered_frames() == 0 && playback.read(buffer.data(), buffer.size() / 2) == 0);
    playback.pause();
    playback.seek(960);
    playback.seek(125);
    playback.seek(20);
    assert(playback.handoff_start_millis() == 20);
    until([&] { return playback.handoff_frame() == 20 * 48; });
    assert(playback.read(buffer.data(), buffer.size() / 2) == 0);
    publish(20 * 48 + capacity);
    playback.resume();
    compare(20);
    playback.seek(960);
    until([&] { return playback.position_millis() == 960; });
    publish(48000);
    out.close();
    source->finish();
    compare(960);
    playback.stop();

    // A failed writer must wake a producer whose first source never arrived.
    const auto failed = std::make_shared<PreparedPcmSource>((root / "failed.wav").string());
    clip.path = failed->staging_path();
    clip.preparing_source = failed;
    AssemblyPlaybackSession waiting(growing, false);
    failed->fail();
    until([&] { return !waiting.error().empty(); });
    assert(waiting.read(buffer.data(), buffer.size() / 2) == 0);
}

void bus_routing(const AssemblyClipSource& input) {
    AssemblyMixPlan plan;
    plan.limiter_enabled = false;
    plan.tracks = {
        AssemblyTrackMix{
            .gain_centibels = -600,
            .clips = {input},
            .sends = {{0, -600}},
        },
        AssemblyTrackMix{
            .gain_centibels = -1200,
            .clips = {input},
            .output_bus_index = 0,
        }
    };
    plan.buses = {AssemblyBusMix{.gain_centibels = -600}};
    const float half = std::pow(10.0F, -6.0F / 20.0F);
    const float direct = 0.3F * half;
    const float expected = direct + 0.3F * (half * half + half * half) * half;
    AssemblyMixer mixer(plan);
    assert(std::abs(mixer.next()[0] - expected) < 0.001F);
    auto controls = assembly_mix_controls(plan);
    controls.tracks[0].send_gain_centibels[0] = -1200;
    const float lower_send = direct + 0.3F * (half * half * half + half * half) * half;
    assert(mixer.update_mix(controls));
    assert(std::abs(mixer.next().back() - lower_send) < 0.001F);
    controls.buses[0].muted = true;
    assert(mixer.update_mix(controls));
    assert(std::abs(mixer.next().back() - direct) < 0.001F);
    controls.bus_count = 0;
    assert(!mixer.update_mix(controls));
    parity(plan);

    auto automated = plan;
    automated.tracks[0].volume_automation = {true, {{0, 0}, {750, -900}, {1000, 0}}};
    automated.buses[0].volume_automation = {true, {{0, -100}, {1000, -800}}};
    automated.render_start_millis = 115;
    automated.render_end_millis = 785;
    parity(automated);

    // A high-pass rejects the DC fixture even after input from both routes.
    CompressorAdjustment compressor{.enabled = true, .threshold_centibels = -3000};
    plan.tracks[1].inserts = {{true, compressor}};
    plan.buses[0].inserts = {{true, AssemblyHighPass{120}}};
    AssemblyMixer filtered(plan);
    assert(std::abs(filtered.next().back() - direct) < 0.001F);
    filtered.seek(300);
    assert(std::abs(filtered.next().front() - direct) < 0.001F);
    parity(plan);

    plan.buses[0].inserts = {{true, ReverbAdjustment{.enabled = true, .mix_percent = 100}}};
    parity(plan);
}

void live_mixing(const AssemblyClipSource& clip, const std::filesystem::path& root) {
    AssemblyMixPlan plan;
    plan.limiter_enabled = false;
    plan.tracks = {AssemblyTrackMix{.clips = {clip}}};
    AssemblyMixer mixer(plan);
    auto controls = assembly_mix_controls(plan);
    assert(std::abs(mixer.next()[0] - 0.3F) < 0.001F);
    controls.tracks[0].gain_centibels = -600;
    controls.tracks[0].pan_percent = 100;
    assert(mixer.update_mix(controls));
    auto block = mixer.next();
    assert(block[0] > 0.29F && block[0] < 0.3F); // 10 ms ramp, no abrupt jump.
    assert(std::abs(block[958]) < 0.00001F);
    assert(std::abs(block.back() - 0.3F * std::pow(10.0F, -0.3F)) < 0.001F);
    const auto peaks = mixer.track_peaks();
    assert(peaks[0].left_dbfs > -11 && peaks[0].right_dbfs > -11); // Ramp still included.
    (void)mixer.next();
    assert(mixer.track_peaks()[0].left_dbfs <= -69);
    assert(std::abs(mixer.track_peaks()[0].right_dbfs - (-16.458F)) < 0.05F);
    auto invalid = controls;
    invalid.track_count = 9;
    assert(!mixer.update_mix(invalid));
    invalid = controls;
    invalid.tracks[0].pan_percent = 101;
    assert(!mixer.update_mix(invalid));

    auto changing = constant_wav(0.1F);
    const auto late = constant_wav(0.3F);
    changing.replace(44 + 24000 * 4, 24000 * 4, late.substr(44 + 24000 * 4));
    const auto path = root / "changing.wav";
    {
        std::ofstream file(path, std::ios::binary);
        file << changing;
    }
    plan.tracks[0].clips[0].path = path.string();
    AssemblyMixer resumed(plan);
    controls = assembly_mix_controls(plan);
    (void)resumed.next();
    (void)resumed.next();
    controls.tracks[0].muted = true;
    assert(resumed.update_mix(controls));
    for (int i = 0; i < 4; ++i)
        (void)resumed.next();
    controls.tracks[0].muted = false;
    assert(resumed.update_mix(controls));
    block = resumed.next();
    assert(std::abs(block.back() - 0.3F) < 0.001F); // Source advanced during silence.

    plan.tracks.push_back(AssemblyTrackMix{.clips = {clip}});
    AssemblyMixer solo(plan);
    controls = assembly_mix_controls(plan);
    controls.tracks[1].solo = true;
    controls.master_gain_centibels = -600;
    assert(solo.update_mix(controls));
    (void)solo.next();
    block = solo.next();
    assert(std::abs(block.back() - 0.3F * std::pow(10.0F, -0.3F)) < 0.001F);
    assert(solo.track_peaks()[0].left_dbfs <= -69);
    assert(std::abs(solo.track_peaks()[1].left_dbfs - (-10.458F)) < 0.05F);

    AssemblyPlaybackSession stream(plan, false);
    until([&] { return stream.buffered_frames() == AssemblyPlaybackSession::capacity_frames; });
    stream.pause();
    for (int i = 0; i < 100; ++i) {
        controls.tracks[1].pan_percent = static_cast<std::int16_t>(i);
        assert(stream.update_mix(controls));
    }
    controls.tracks[1].muted = true;
    assert(stream.update_mix(controls));
    stream.seek(500);
    until([&] { return stream.position_millis() == 500; });
    stream.resume();
    until([&] { return stream.buffered_frames() >= 4096; });
    std::array<float, 2048> output{};
    assert(stream.read(output.data(), 1024) == 1024);
    for (float sample : output)
        assert(sample == 0);
    assert(stream.track_count() == 2 && stream.track_peaks()[1].left_dbfs <= -69);
    stream.stop();
    assert(!stream.update_mix(controls));
}
void repeated_boundary_recovery(AssemblyClipSource clip) {
    clip.gain_centibels = -2400;
    clip.timeline_start_millis = 14'399'000;
    AssemblyMixPlan plan;
    plan.limiter_enabled = false;
    plan.render_start_millis = 14'399'200;
    plan.render_end_millis = 14'399'800;
    plan.tracks.assign(
        8,
        AssemblyTrackMix{
            .gain_centibels = -2400,
            .clips = std::vector<AssemblyClipSource>(32, clip)
        }
    );
    // Keep the overlapping test window and fill the rest of the capacity with
    // earlier clips so the session also validates a complete maximum-size plan.
    const auto overlapping_clips = plan.tracks.size() * plan.tracks.front().clips.size();
    for (std::size_t index = overlapping_clips; index < kMaximumAssemblyClips; ++index) {
        auto earlier = clip;
        earlier.timeline_start_millis = index * 1000;
        plan.tracks[index % plan.tracks.size()].clips.push_back(std::move(earlier));
    }
    for (int cycle = 0; cycle < 12; ++cycle) {
        // Fail at different block boundaries, then retry with a fresh renderer/session.
        int blocks = 0;
        MemorySink partial;
        bool cancelled = false;
        try {
            (void)OfflineAssemblyWavRenderer::render(
                plan,
                partial,
                {.cancelled = [&] { return blocks >= cycle % 4; },
                 .progress = [&](double) { ++blocks; }}
            );
        } catch (const OfflineRenderCancelled&) {
            cancelled = true;
        }
        assert(cancelled && partial.bytes_.size() <= 44 + 3 * 4096 * 6);
        parity(plan);
        AssemblyPlaybackSession session(plan, false);
        until([&] { return session.buffered_frames() >= 4096 || !session.error().empty(); });
        assert(session.error().empty() && session.buffered_frames() <= session.capacity_frames);
        session.seek(300);
        session.seek(100);
        until([&] {
            return session.position_millis() == 100 && session.buffered_frames() >= 4096;
        });
        session.pause();
        const auto started = Clock::now();
        session.stop();
        assert(Clock::now() - started < 500ms);
    }
    plan.tracks[0].clips.push_back(clip);
    bool rejected = false;
    try {
        AssemblyMixer excess(plan);
    } catch (const std::invalid_argument&) {
        rejected = true;
    }
    assert(rejected); // The first clip beyond the capacity must fail before opening any source.
    std::cout << "12 cancellation/retry/seek/stop cycles at 4 hours and " << kMaximumAssemblyClips
              << " clips passed\n";
}

void mix_impact(const AssemblyClipSource& source) {
    AssemblyMixPlan original;
    original.limiter_enabled = false;
    original.render_start_millis = 200;
    original.render_end_millis = 900;
    original.tracks = {AssemblyTrackMix{.clips = {source}, .output_bus_index = 0}};
    original.buses = {
        AssemblyBusMix{.inserts = {AssemblyInsert{.settings = AssemblyHighPass{80}}}}
    };
    auto candidate = original;
    auto local = source;
    local.timeline_start_millis = 400;
    local.source_end_millis = 450 - 400;
    candidate.tracks.front().clips.push_back(local);
    const std::array edits{AssemblyFrameRange{400 * 48, 450 * 48}};
    const auto impact = AudioExporter::measure_assembly_impact(original, candidate, edits);
    assert(impact.window.start_frame == 200 * 48 && impact.window.end_frame == 900 * 48);
    assert(impact.outside_frame_count == 650 * 48 && impact.outside_differences.size() == 1);

    MemorySink reference, edited;
    const auto a = AudioExporter::render_assembly(original, reference, {});
    const auto b = AudioExporter::render_assembly(candidate, edited, {});
    assert(a.frame_count == 700 * 48 && b.frame_count == a.frame_count);
    constexpr std::size_t frame_bytes = 6;
    // With no trailing metadata the data chunk ends at the end of the container.
    const auto reference_pcm = reference.bytes_.size() - a.frame_count * frame_bytes;
    const auto edited_pcm = edited.bytes_.size() - b.frame_count * frame_bytes;
    std::uint64_t first = 0, last = 0;
    for (std::uint64_t index = 0; index < a.frame_count; ++index) {
        const auto frame = impact.window.start_frame + index;
        if (frame >= edits.front().start_frame && frame < edits.front().end_frame)
            continue;
        if (std::memcmp(
                reference.bytes_.data() + reference_pcm + index * frame_bytes,
                edited.bytes_.data() + edited_pcm + index * frame_bytes,
                frame_bytes
            )
            == 0)
            continue;
        if (first == 0)
            first = frame;
        last = frame + 1;
    }
    assert(
        first == impact.outside_differences.front().start_frame && first >= edits.front().end_frame
    );
    assert(last == impact.outside_differences.front().end_frame && last > first);

    original.buses.front().inserts.front().enabled = false;
    candidate.buses.front().inserts.front().enabled = false;
    assert(
        AudioExporter::measure_assembly_impact(original, candidate, edits)
            .outside_differences.empty()
    );
}

void effect_tail_impact(const AssemblyClipSource& source) {
    constexpr std::uint64_t audition_end = 950;
    const std::array edits{AssemblyFrameRange{400 * 48, 450 * 48}};
    auto last = source;
    last.timeline_start_millis = 19'000;
    AssemblyMixPlan original;
    original.limiter_enabled = false;
    original.tracks = {AssemblyTrackMix{.clips = {source, last}, .output_bus_index = 0}};
    original.buses = {AssemblyBusMix{
        .inserts = {AssemblyInsert{
            .settings =
                EchoAdjustment{.delay_millis = 1200, .feedback_percent = 75, .mix_percent = 100}
        }}
    }};
    auto candidate = original;
    auto local = source;
    local.timeline_start_millis = 400;
    local.source_end_millis = 50;
    candidate.tracks.front().clips.push_back(local);

    original.render_end_millis = candidate.render_end_millis = audition_end;
    assert(
        AudioExporter::measure_assembly_impact(original, candidate, edits)
            .outside_differences.empty()
    );
    original.render_end_millis = candidate.render_end_millis = 0;
    const auto delay =
        AudioExporter::measure_assembly_impact(original, candidate, edits, {}, audition_end * 48);
    assert(delay.window.end_frame == 20'000 * 48 && delay.outside_differences.size() == 1);
    assert(delay.first_difference_after_preview == (400 + 1200) * 48);
    assert(delay.outside_differences.front().start_frame == *delay.first_difference_after_preview);
    assert(delay.outside_differences.front().end_frame > 12'000 * 48);
    const auto sequential = AudioExporter::measure_assembly_impact(original, candidate, edits);
    assert(sequential.outside_differences.size() == 1);
    assert(
        sequential.outside_differences.front().start_frame
        == delay.outside_differences.front().start_frame
    );
    assert(
        sequential.outside_differences.front().end_frame
        == delay.outside_differences.front().end_frame
    );

    bool stop = false;
    try {
        (void)AudioExporter::measure_assembly_impact(
            original,
            candidate,
            edits,
            {.cancelled = [&] { return stop; }, .progress = [&](double) { stop = true; }},
            audition_end * 48
        );
        assert(false && "cancellation must not return a partial mix impact report");
    } catch (const OfflineRenderCancelled&) {
        assert(stop);
    }

    // A jump well past the default warmup still receives the repaired input.
    constexpr std::uint64_t cue_millis = 16'384;
    candidate.keep_window_history = true;
    AssemblyMixer played_through(candidate), jumped(candidate);
    while (played_through.position_frames() < cue_millis * 48)
        (void)played_through.next();
    jumped.seek(cue_millis);
    assert(std::ranges::equal(played_through.next(), jumped.next()));

    const AssemblyInsert reverb{
        .settings = ReverbAdjustment{
            .enabled = true,
            .mix_percent = 65,
            .pre_delay_millis = 120,
            .decay_millis = 4200
        }
    };
    original.buses.front().inserts.front() = candidate.buses.front().inserts.front() = reverb;
    const auto room =
        AudioExporter::measure_assembly_impact(original, candidate, edits, {}, audition_end * 48);
    assert(room.first_difference_after_preview.has_value() && room.outside_differences.size() == 1);
    assert(room.outside_differences.front().end_frame > audition_end * 48);
}

int main() {
    const auto root =
        std::filesystem::temp_directory_path()
        / ("echo-stream-contract-" + std::to_string(Clock::now().time_since_epoch().count()));
    std::filesystem::create_directories(root);
    const auto source = root / "source.wav";
    {
        std::ofstream file(source, std::ios::binary);
        file << constant_wav(0.3F);
    }
    AssemblyClipSource clip{.path = source.string(), .source_end_millis = 1000};
    growing_pcm(root);
    live_mixing(clip, root);
    bus_routing(clip);
    mix_impact(clip);
    effect_tail_impact(clip);
    repeated_boundary_recovery(clip);
    AssemblyMixPlan plan;
    plan.tracks = {
        AssemblyTrackMix{.clips = {clip}},
        AssemblyTrackMix{.pan_percent = -50, .clips = {clip}}
    };
    plan.tracks[1].clips[0].timeline_start_millis = 250;
    plan.tracks[0].clips[0].fade_in_millis = 120;
    plan.tracks[0].clips[0].fade_out_millis = 90;
    plan.tracks[0].clips[0].gain_envelope_enabled = true;
    plan.tracks[0].clips[0].gain_envelope = {{0, 0}, {500, -600}, {1000, 0}};
    parity(plan);
    plan.master_gain_centibels = 1200;
    parity(plan); // Actively limiting; same partition/state as export.
    plan.render_start_millis = 125;
    plan.render_end_millis = 999;
    parity(plan);
    plan.tracks[1].solo = true;
    parity(plan);

    // A non-canonical WAV layout still takes the general decoder path.
    auto extra = constant_wav(-0.3F);
    const std::uint32_t extraSize = static_cast<std::uint32_t>(extra.size());
    extra.insert(12, std::string("JUNK\0\0\0\0", 8));
    std::memcpy(extra.data() + 4, &extraSize, sizeof(extraSize));
    const auto extended = root / "extended.wav";
    {
        std::ofstream file(extended, std::ios::binary);
        file << extra;
    }
    AssemblyMixPlan fallback;
    fallback.limiter_enabled = false;
    fallback.tracks = {AssemblyTrackMix{.clips = {clip}}};
    fallback.tracks[0].clips[0].path = extended.string();
    MemorySink negative;
    (void)OfflineAssemblyWavRenderer::render(fallback, negative);
    assert(std::abs(pcm24(negative.bytes_, 123, 0) + 0.3F) < 0.001F);
    // Our own WAV delivery with trailing disclosure metadata is valid input too.
    MemorySink disclosed;
    const std::string comment =
        R"(Echo source disclosure: {"schema":"echo.source-disclosure.v1","scope":"referenced_sources","kinds":["ai_generated"]})";
    (void)OfflineAssemblyWavRenderer::render(fallback, disclosed, {}, comment);
    const auto disclosed_path = root / "disclosed.wav";
    {
        std::ofstream file(disclosed_path, std::ios::binary);
        file.write(
            reinterpret_cast<const char*>(disclosed.bytes_.data()),
            static_cast<std::streamsize>(disclosed.bytes_.size())
        );
    }
    auto disclosed_plan = fallback;
    disclosed_plan.tracks[0].clips[0].path = disclosed_path.string();
    {
        AssemblyMixer disclosed_mixer(disclosed_plan);
        assert(std::abs(disclosed_mixer.next()[0] + 0.3F) < 0.001F);
    }
    parity(disclosed_plan);
    // Extra metadata must not let a partial PCM payload bypass truncation checks,
    // even when the requested clip lies entirely within the bytes that survived.
    std::filesystem::resize_file(disclosed_path, 44 + 48000 * 6 / 2);
    disclosed_plan.tracks[0].clips[0].source_end_millis = 100;
    bool disclosed_truncated = false;
    try {
        AssemblyMixer broken(disclosed_plan);
        (void)broken.next();
    } catch (const std::runtime_error&) {
        disclosed_truncated = true;
    }
    assert(disclosed_truncated);
    {
        std::ofstream repaired(disclosed_path, std::ios::binary | std::ios::trunc);
        repaired.write(
            reinterpret_cast<const char*>(disclosed.bytes_.data()),
            static_cast<std::streamsize>(disclosed.bytes_.size())
        );
    }
    parity(disclosed_plan); // A repaired source can be retried without stale failed state.
    // Re-read the actual PCM24 output, including signed samples and exact seek.
    const auto pcm = root / "prepared.wav";
    {
        std::ofstream file(pcm, std::ios::binary);
        file.write(
            reinterpret_cast<const char*>(negative.bytes_.data()),
            static_cast<std::streamsize>(negative.bytes_.size())
        );
    }
    fallback.tracks[0].clips[0].path = pcm.string();
    fallback.render_start_millis = 137;
    parity(fallback);
    AssemblyMixer direct(fallback);
    direct.seek(11);
    assert(std::abs(direct.next()[0] + 0.3F) < 0.001F);
    // An otherwise canonical header must never hide truncated source data.
    std::filesystem::resize_file(pcm, 100);
    bool truncated = false;
    try {
        AssemblyMixer broken(fallback);
        (void)broken.next();
    } catch (const std::runtime_error&) {
        truncated = true;
    }
    assert(truncated);

    AssemblyMixPlan longPlan;
    longPlan.limiter_enabled = false;
    longPlan.tracks = {AssemblyTrackMix{.clips = {clip, clip}}};
    longPlan.tracks[0].clips[1].timeline_start_millis = 14399000;
    {
        AssemblyPlaybackSession standby(longPlan, false);
        std::array<float, 128> aligned{};
        constexpr std::uint64_t target_frame = 47'995;
        // The target is beyond the ring capacity and between whole milliseconds.
        // Repeated reads discard stale data until a full aligned block is ready.
        until([&] { return standby.read_aligned(aligned.data(), 64, target_frame, 128) == 64; });
        assert(standby.position_frames() == target_frame + 64);
        for (std::size_t frame = 0; frame < aligned.size() / 2; ++frame)
            assert(std::abs(aligned[frame * 2] - (frame < 5 ? 0.3F : 0.0F)) < 0.001F);
        assert(standby.read_aligned(aligned.data(), 64, target_frame, 128) == 0);
        assert(standby.position_frames() == target_frame + 64);
        AssemblyPlaybackSession at_cursor(longPlan, false, 750);
        assert(at_cursor.position_frames() == 750 * 48);
        until([&] { return at_cursor.read_aligned(aligned.data(), 64, 750 * 48, 128) == 64; });
        assert(std::abs(aligned[0] - 0.3F) < 0.001F);
    }
    auto started = Clock::now();
    AssemblyPlaybackSession stream(longPlan, false);
    until([&] { return stream.buffered_frames() >= 4096; });
    const auto firstReady =
        std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - started).count();
    assert(firstReady < 2000 && stream.duration_millis() == 14400000);
    until([&] { return stream.buffered_frames() == AssemblyPlaybackSession::capacity_frames; });
    std::array<float, 2048> buffer{};
    stream.pause();
    assert(stream.read(buffer.data(), 1024) == 0);
    stream.seek(2000);
    assert(stream.handoff_start_millis() == 2000);
    until([&] { return stream.handoff_frame() == 2000 * 48; });
    stream.resume();
    until([&] { return stream.buffered_frames() >= 4096; });
    assert(stream.read(buffer.data(), 1024) == 1024);
    for (float sample : buffer)
        assert(sample == 0); // Buffered audio before seek must not leak into this gap.
    for (int i = 0; i < 40; ++i) {
        stream.seek(0);
        stream.seek(700);
        stream.seek(500);
        until([&] { return stream.position_millis() == 500; });
        until([&] { return stream.buffered_frames() >= 4096; });
        assert(stream.read(buffer.data(), 1024) == 1024);
        assert(std::abs(buffer[0] - 0.3F) < 0.001F);
    }
    stream.seek(std::numeric_limits<std::uint64_t>::max());
    until([&] { return stream.is_ended() && stream.buffered_frames() == 0; });
    assert(stream.position_millis() == stream.duration_millis());
    stream.seek(0);
    until([&] { return stream.position_millis() == 0 && stream.buffered_frames() > 0; });
    started = Clock::now();
    stream.stop();
    assert(Clock::now() - started < 500ms && stream.read(buffer.data(), 1024) == 0);
    auto invalid = longPlan;
    invalid.tracks[0].clips[0].path = (root / "missing.wav").string();
    AssemblyPlaybackSession failed(invalid);
    until([&] { return !failed.error().empty(); });
    failed.stop();
    invalid = longPlan;
    invalid.tracks[0].clips[0].timeline_start_millis = std::numeric_limits<std::uint64_t>::max();
    bool rejected = false;
    try {
        AssemblyMixer mixer(invalid);
    } catch (const std::invalid_argument&) {
        rejected = true;
    }
    assert(rejected);

    AssemblyMixPlan dense;
    dense.limiter_enabled = false;
    clip.gain_centibels = -2400;
    dense.tracks.assign(
        kMaximumAssemblyTracks,
        AssemblyTrackMix{
            .gain_centibels = -2400,
            .clips = std::vector<AssemblyClipSource>(256 / kMaximumAssemblyTracks, clip)
        }
    );
    started = Clock::now();
    AssemblyPlaybackSession crowded(dense, false);
    until([&] { return crowded.buffered_frames() >= 4096 || !crowded.error().empty(); });
    assert(crowded.error().empty());
    const auto denseReady =
        std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - started).count();
    assert(denseReady < 1000);
    assert(crowded.read(buffer.data(), 1024) == 1024);
    const float denseSample = 256 * 0.3F * std::pow(10.0F, -48.0F / 20.0F);
    assert(std::abs(buffer[0] - denseSample) < 0.001F);
    crowded.seek(500);
    until([&] { return crowded.position_millis() == 500 && crowded.buffered_frames() >= 4096; });
    assert(crowded.read(buffer.data(), 1024) == 1024);
    assert(std::abs(buffer[0] - denseSample) < 0.001F);
    started = Clock::now();
    crowded.stop();
    assert(Clock::now() - started < 500ms);
    std::filesystem::remove_all(root);
    std::cout << "Offline/stream parity, 4-hour bounded playback (first buffer " << firstReady
              << " ms), " << kMaximumAssemblyTracks
              << " tracks / 256 overlapping clips (first buffer " << denseReady
              << " ms), seek, pause, stop and decode failure passed\n";
}
