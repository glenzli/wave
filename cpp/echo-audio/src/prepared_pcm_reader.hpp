#pragma once

#include "echo/audio/prepared_pcm_source.hpp"

#include <array>
#include <cstdint>
#include <cstdio>
#include <limits>
#include <memory>
#include <span>
#include <string>

namespace echo::audio {
// Direct, bounded reads of the exact PCM WAV layout emitted by Echo's renderer.
// Other layouts return nullptr and retain the general decoder path.
class PreparedPcmReader {
  public:
    static std::unique_ptr<PreparedPcmReader> open(
        const std::string& path,
        std::shared_ptr<const PreparedPcmSource> preparing_source,
        const OfflineRenderCallbacks& callbacks
    );
    void seek(std::uint64_t frame);
    std::size_t read(std::span<float> stereo, const OfflineRenderCallbacks& callbacks);

  private:
    using Input = std::unique_ptr<std::FILE, decltype(&std::fclose)>;
    PreparedPcmReader(
        Input input,
        std::uint32_t bytes,
        unsigned sample_bytes,
        std::shared_ptr<const PreparedPcmSource> preparing_source
    );
    void seek_input(std::uint64_t offset);
    std::shared_ptr<const PreparedPcmSource> preparing_source_;
    Input input_;
    std::uint64_t frames_;
    std::uint64_t cursor_ = 0;
    std::uint64_t input_offset_ = std::numeric_limits<std::uint64_t>::max();
    unsigned sample_bytes_;
    std::array<unsigned char, 4096 * 2 * 3> bytes_{};
};
} // namespace echo::audio
