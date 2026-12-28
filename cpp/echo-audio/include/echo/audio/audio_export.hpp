#pragma once
#include "echo/audio/adjustment.hpp"
#include "echo/audio/assembly.hpp"
#include "echo/audio/offline_render.hpp"
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace echo::audio {
// Delivery conversion follows the 48 kHz authored DSP graph. It does not change originals.
struct AudioExportProfile {
    std::string format = "wav_pcm24";
    std::uint32_t sample_rate = 48000;
    std::uint32_t channels = 2;
    std::uint32_t bitrate_kbps = 192;
    // Filled only by an explicit delivery opt-in, never by preview or source tags.
    std::string memory_notes;
    std::string memory_place;
    std::string memory_time;
    void validate() const;
    [[nodiscard]] bool encoder_available() const;
    std::string extension() const;
    std::uint16_t bit_depth() const;
};
struct AssemblyFrameRange {
    std::uint64_t start_frame;
    std::uint64_t end_frame;
};
struct AssemblyMixImpact {
    AssemblyFrameRange window;
    std::uint64_t outside_frame_count = 0;
    // First through last changed frame in each gap between edits.
    std::vector<AssemblyFrameRange> outside_differences;
    std::optional<std::uint64_t> first_difference_after_preview;
};
class AudioExporter {
  public:
    static OfflineRenderResult render(
        const std::string& path,
        const PlaybackAdjustment& adjustment,
        RenderByteSink& sink,
        const AudioExportProfile& profile,
        const OfflineRenderCallbacks& callbacks = {},
        std::string_view comment = {}
    );
    static OfflineRenderResult render_assembly(
        const AssemblyMixPlan& plan,
        RenderByteSink& sink,
        const AudioExportProfile& profile,
        const OfflineRenderCallbacks& callbacks = {},
        std::string_view comment = {}
    );
    // Compare the same bounded window with WAV24 delivery conversion, without writing files.
    static AssemblyMixImpact measure_assembly_impact(
        const AssemblyMixPlan& original,
        const AssemblyMixPlan& candidate,
        std::span<const AssemblyFrameRange> edits,
        const OfflineRenderCallbacks& callbacks = {},
        std::optional<std::uint64_t> preview_end_frame = std::nullopt
    );
};
} // namespace echo::audio
