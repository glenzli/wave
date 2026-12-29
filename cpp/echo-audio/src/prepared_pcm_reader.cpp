#include "prepared_pcm_reader.hpp"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <utility>

namespace echo::audio {
namespace {
constexpr unsigned kHeaderBytes = 44;

std::uint32_t little(const unsigned char* value, unsigned size) {
    std::uint32_t result = 0;
    for (unsigned i = 0; i < size; ++i)
        result |= static_cast<std::uint32_t>(value[i]) << (i * 8);
    return result;
}
} // namespace

PreparedPcmSource::PreparedPcmSource(std::string staging_path) :
    staging_path_(std::move(staging_path)) {}

PreparedPcmSource::~PreparedPcmSource() {
    std::error_code ignored;
    std::filesystem::remove(staging_path_, ignored);
}

void PreparedPcmSource::publish_bytes(std::uint64_t size) {
    {
        std::lock_guard lock(mutex_);
        if (size <= available_bytes_)
            return;
        available_bytes_ = size;
        if (size >= window_begin_)
            available_bytes_ = std::max(size, window_end_);
        if (next_notification_byte_ == 0 || available_bytes_ < next_notification_byte_)
            return;
        next_notification_byte_ = 0;
    }
    changed_.notify_all();
}

void PreparedPcmSource::publish_window(std::uint64_t begin, std::uint64_t end) {
    {
        std::lock_guard lock(mutex_);
        window_begin_ = begin;
        window_end_ = end;
        // The same write produced the canonical header. Bytes between the
        // header and this window are still unavailable to the mixer.
        available_bytes_ = std::max(available_bytes_, std::uint64_t{kHeaderBytes});
    }
    changed_.notify_all();
}

void PreparedPcmSource::finish(std::string cached_path) {
    {
        std::lock_guard lock(mutex_);
        cached_path_ = std::move(cached_path);
        finished_ = true;
    }
    changed_.notify_all();
}

void PreparedPcmSource::fail() {
    {
        std::lock_guard lock(mutex_);
        if (finished_)
            return;
        failed_ = true;
        finished_ = true;
    }
    changed_.notify_all();
}

std::string PreparedPcmSource::read_path(const OfflineRenderCallbacks& callbacks) const {
    wait_for_bytes(0, kHeaderBytes, callbacks);
    std::lock_guard lock(mutex_);
    return cached_path_.empty() ? staging_path_ : cached_path_;
}

void PreparedPcmSource::wait_for_bytes(
    std::uint64_t begin,
    std::uint64_t end,
    const OfflineRenderCallbacks& callbacks
) const {
    std::unique_lock lock(mutex_);
    const auto cancelled = [&] { return callbacks.cancelled && callbacks.cancelled(); };
    const auto ready = [&] {
        return end <= available_bytes_ || (begin >= window_begin_ && end <= window_end_);
    };
    while (!ready() && !finished_ && !cancelled()) {
        // A far seek may wait through thousands of writes. Wake readers when
        // the earliest requested byte arrives, while still checking cancellation.
        if (next_notification_byte_ == 0 || end < next_notification_byte_)
            next_notification_byte_ = end;
        changed_.wait_for(lock, std::chrono::milliseconds(10));
    }
    if (cancelled())
        throw OfflineRenderCancelled();
    if (failed_ || (!ready() && cached_path_.empty()))
        throw std::runtime_error("prepared audio source did not reach the requested frame");
}

std::unique_ptr<PreparedPcmReader> PreparedPcmReader::open(
    const std::string& path,
    std::shared_ptr<const PreparedPcmSource> preparing_source,
    const OfflineRenderCallbacks& callbacks
) {
    const auto resolved_path = preparing_source ? preparing_source->read_path(callbacks) : path;
    if (preparing_source && resolved_path != preparing_source->staging_path())
        preparing_source.reset();
    std::ifstream input;
    // Read only bytes cleared by the writer. Read-ahead could retain sparse
    // bytes that were still unpublished when a preceding block was read.
    if (preparing_source)
        input.rdbuf()->pubsetbuf(nullptr, 0);
    input.open(resolved_path, std::ios::binary);
    std::array<unsigned char, kHeaderBytes> header{};
    if (!input.read(
            reinterpret_cast<char*>(header.data()),
            static_cast<std::streamsize>(header.size())
        ))
        return nullptr;
    const auto* h = header.data();
    if (std::memcmp(h, "RIFF", 4) || std::memcmp(h + 8, "WAVEfmt ", 8) || little(h + 16, 4) != 16
        || little(h + 20, 2) != 1 || little(h + 22, 2) != 2 || little(h + 24, 4) != 48000
        || std::memcmp(h + 36, "data", 4))
        return nullptr;
    const auto bits = little(h + 34, 2);
    if (bits != 16 && bits != 24)
        return nullptr;
    const unsigned sample_bytes = bits / 8;
    const auto bytes = little(h + 40, 4);
    const auto riff_bytes = static_cast<std::uint64_t>(little(h + 4, 4));
    if (little(h + 28, 4) != 48000 * 2 * sample_bytes || little(h + 32, 2) != 2 * sample_bytes
        || bytes % (2 * sample_bytes) || riff_bytes < 36ULL + bytes)
        throw std::runtime_error("invalid prepared PCM header");
    if (!preparing_source) {
        input.seekg(0, std::ios::end);
        if (!input
            || input.tellg() < static_cast<std::streamoff>(kHeaderBytes + std::uint64_t{bytes}))
            throw std::runtime_error("truncated prepared PCM source");
    }
    // Valid delivery WAVs may carry metadata after PCM. Only our exact cache layout
    // belongs to this fast path; let the general decoder interpret extra RIFF chunks.
    if (riff_bytes != 36ULL + bytes)
        return nullptr;
    return std::unique_ptr<PreparedPcmReader>(
        new PreparedPcmReader(std::move(input), bytes, sample_bytes, std::move(preparing_source))
    );
}

PreparedPcmReader::PreparedPcmReader(
    std::ifstream input,
    std::uint32_t bytes,
    unsigned sample_bytes,
    std::shared_ptr<const PreparedPcmSource> preparing_source
) :
    preparing_source_(std::move(preparing_source)), input_(std::move(input)),
    frames_(bytes / (2 * sample_bytes)), sample_bytes_(sample_bytes) {
    seek(0);
}

void PreparedPcmReader::seek(std::uint64_t frame) {
    cursor_ = std::min(frame, frames_);
    input_.clear();
    input_.seekg(static_cast<std::streamoff>(kHeaderBytes + cursor_ * 2 * sample_bytes_));
    if (!input_)
        throw std::runtime_error("cannot seek prepared PCM source");
}

std::size_t
PreparedPcmReader::read(std::span<float> stereo, const OfflineRenderCallbacks& callbacks) {
    const auto frames = static_cast<std::size_t>(
        std::min<std::uint64_t>({frames_ - cursor_, stereo.size() / 2, 4096})
    );
    if (frames == 0)
        return 0;
    const auto count = frames * 2 * sample_bytes_;
    if (preparing_source_)
        preparing_source_->wait_for_bytes(
            kHeaderBytes + cursor_ * 2 * sample_bytes_,
            kHeaderBytes + (cursor_ + frames) * 2 * sample_bytes_,
            callbacks
        );
    auto* destination = reinterpret_cast<char*>(bytes_.data());
    const auto requested = static_cast<std::streamsize>(count);
    if (!input_.read(destination, requested) && preparing_source_) {
        // stdio can retain an EOF from read-ahead before the writer published
        // this block. Reposition on the same inode and retry the exact range.
        seek(cursor_);
        input_.read(destination, requested);
    }
    if (!input_) {
        std::string message = "cannot read prepared PCM source at frame " + std::to_string(cursor_)
                              + " (expected " + std::to_string(count) + " bytes, read "
                              + std::to_string(input_.gcount()) + ")";
        if (preparing_source_) {
            std::error_code error;
            const auto size = std::filesystem::file_size(preparing_source_->staging_path(), error);
            if (!error)
                message += "; growing source has " + std::to_string(size) + " bytes";
        }
        throw std::runtime_error(message);
    }
    const std::uint32_t sign = 1U << (sample_bytes_ * 8 - 1);
    const float scale = 1.0F / static_cast<float>(sign);
    for (std::size_t i = 0; i < frames * 2; ++i) {
        const auto raw = little(bytes_.data() + i * sample_bytes_, sample_bytes_);
        const auto sample = static_cast<std::int32_t>(raw)
                            - ((raw & sign) ? static_cast<std::int32_t>(sign * 2) : 0);
        stereo[i] = static_cast<float>(sample) * scale;
    }
    cursor_ += frames;
    return frames;
}
} // namespace echo::audio
