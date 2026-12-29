#pragma once

#include "echo/audio/offline_render.hpp"

#include <condition_variable>
#include <mutex>
#include <string>

namespace echo::audio {

/// A privately owned, growing canonical PCM WAV. One writer publishes bytes
/// after they become readable. Only the mixer producer waits for them.
class PreparedPcmSource {
  public:
    explicit PreparedPcmSource(std::string staging_path);
    ~PreparedPcmSource();

    void publish_bytes(std::uint64_t size);
    void publish_window(std::uint64_t begin, std::uint64_t end);
    void finish(std::string cached_path = {});
    void fail();

    const std::string& staging_path() const {
        return staging_path_;
    }
    std::string read_path(const OfflineRenderCallbacks& callbacks) const;
    void wait_for_bytes(
        std::uint64_t begin,
        std::uint64_t end,
        const OfflineRenderCallbacks& callbacks
    ) const;

  private:
    const std::string staging_path_;
    mutable std::mutex mutex_;
    mutable std::condition_variable changed_;
    std::string cached_path_;
    std::uint64_t available_bytes_ = 0;
    std::uint64_t window_begin_ = 0;
    std::uint64_t window_end_ = 0;
    mutable std::uint64_t next_notification_byte_ = 0;
    bool finished_ = false;
    bool failed_ = false;
};

} // namespace echo::audio
