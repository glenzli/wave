#pragma once
#include <optional>
#include <string_view>

#include <string>

#include "echo/audio/adjustment.hpp"
#include "echo/audio/offline_render.hpp"

namespace echo::audio {

enum class WavPcmDepth : std::uint8_t { Pcm16 = 16, Pcm24 = 24 };

/// Streams the authored adjustment graph into a canonical 48 kHz stereo,
/// 24-bit PCM WAV. Memory use is constant in source duration.
class OfflineWavRenderer {
  public:
    [[nodiscard]] static OfflineRenderResult render(
        const std::string& sourcePath,
        const PlaybackAdjustment& adjustment,
        RenderByteSink& sink,
        const OfflineRenderCallbacks& callbacks = {},
        WavPcmDepth depth = WavPcmDepth::Pcm24,
        std::string_view comment = {}
    );

    /// Writes PCM for the mixer's private source cache, including any causal
    /// processing from frame zero. A zero frame limit prepares the whole source.
    static void prepare_mix_source(
        const std::string& sourcePath,
        const PlaybackAdjustment& adjustment,
        RenderByteSink& sink,
        std::uint64_t maximumFrames,
        const OfflineRenderCallbacks& callbacks = {}
    );

    struct PcmWindow {
        std::uint64_t begin_byte;
        std::uint64_t end_byte;
    };

    // Write a bounded startup window at the byte offsets of the full prepared
    // WAV. With an adjustment, process its history before the lead-in first.
    // Unsupported sources leave the sink untouched.
    [[nodiscard]] static std::optional<PcmWindow> prepare_mix_window(
        const std::string& sourcePath,
        const PlaybackAdjustment* adjustment,
        RenderByteSink& sink,
        std::uint64_t firstFrame,
        std::uint64_t maximumFrames,
        const OfflineRenderCallbacks& callbacks = {}
    );
};

} // namespace echo::audio
