//! Portable host adapter; preparation, DSP and encoding remain in AudioExporter.
#include "cxx_bridge.hpp"
#include "echo/audio/audio_export.hpp"
#include <stdexcept>

namespace echo::bridge {
namespace {
audio::AudioExportProfile export_profile(const FfiRenderProfile& profile) {
    return {
        .format = std::string(profile.format),
        .sample_rate = profile.sample_rate,
        .channels = profile.channels,
        .bitrate_kbps = profile.bitrate_kbps
    };
}
class HostSink final : public audio::RenderByteSink {
  public:
    explicit HostSink(RenderSink& sink) : sink_(sink) {}
    void write(std::span<const std::byte> bytes) override {
        sink_.write({reinterpret_cast<const std::uint8_t*>(bytes.data()), bytes.size()});
    }
    void seek(std::uint64_t offset) override {
        sink_.seek(offset);
    }

  private:
    RenderSink& sink_;
};
} // namespace

bool render_profile_available_bridge(const FfiRenderProfile& profile) {
    return export_profile(profile).encoder_available();
}

FfiRenderEvidence render_audio_bridge(
    rust::Str source,
    const FfiRenderControls& controls,
    const FfiRenderProfile& profile,
    RenderSink& sink,
    rust::Str comment
) {
    // The Rust service admits the complete default graph plus these controls.
    // Unsupported saved fields are rejected before reaching this shim.
    audio::PlaybackAdjustment adjustment;
    adjustment.trim_start_millis = controls.trim_start_millis;
    adjustment.trim_end_millis = controls.trim_end_millis;
    adjustment.fade_in_millis = controls.fade_in_millis;
    adjustment.fade_out_millis = controls.fade_out_millis;
    adjustment.gain_centibels = controls.gain_centibels;
    adjustment.low_cut_hertz = controls.low_cut_hertz;
    if (controls.equalizer_bands.size() != audio::kParametricEqualizerBandCount)
        throw std::runtime_error("equalizer must contain exactly six bands");
    adjustment.equalizer.enabled = controls.equalizer_enabled;
    for (std::size_t index = 0; index < audio::kParametricEqualizerBandCount; ++index) {
        const auto& band = controls.equalizer_bands[index];
        if (band.filter_kind > 3)
            throw std::runtime_error("unknown equalizer filter kind");
        adjustment.equalizer.bands[index] = {
            band.enabled,
            static_cast<audio::EqualizerFilterKind>(band.filter_kind),
            band.frequency_hertz,
            band.q_hundredths,
            band.gain_centibels,
        };
    }
    adjustment.edit_segments.reserve(controls.edit_segments.size());
    for (const auto& segment : controls.edit_segments) {
        if (segment.state > 2 || segment.fade_in_curve > 2 || segment.fade_out_curve > 2)
            throw std::runtime_error("unknown source segment state or fade curve");
        adjustment.edit_segments.push_back({
            .source_start_millis = segment.source_start_millis,
            .source_end_millis = segment.source_end_millis,
            .state = static_cast<audio::EditSegmentState>(segment.state),
            .gain_centibels = segment.gain_centibels,
            .fade_in_millis = segment.fade_in_millis,
            .fade_out_millis = segment.fade_out_millis,
            .fade_in_curve = static_cast<audio::FadeCurve>(segment.fade_in_curve),
            .fade_out_curve = static_cast<audio::FadeCurve>(segment.fade_out_curve),
            .gap_after_millis = segment.gap_after_millis,
        });
    }
    HostSink destination(sink);
    audio::OfflineRenderCallbacks callbacks;
    callbacks.cancelled = [&] { return sink.expired(); };
    try {
        if (sink.expired())
            throw audio::OfflineRenderCancelled();
        const auto result = audio::AudioExporter::render(
            std::string(source),
            adjustment,
            destination,
            export_profile(profile),
            callbacks,
            std::string(comment)
        );
        return FfiRenderEvidence{
            .frame_count = result.frame_count,
            .size_bytes = result.size_bytes,
            .sample_rate = result.sample_rate,
            .channel_count = result.channel_count,
            .bit_depth = result.bit_depth,
            .integrated_lufs = result.integrated_lufs,
            .true_peak_dbtp = result.true_peak_dbtp,
        };
    } catch (const audio::OfflineRenderCancelled&) {
        throw std::runtime_error("[render_cancelled] cooperative render deadline elapsed");
    }
}
} // namespace echo::bridge
