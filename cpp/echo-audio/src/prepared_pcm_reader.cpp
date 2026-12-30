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
constexpr unsigned kPcm24FrameBytes = 6;
using Clock = std::chrono::steady_clock;

std::uint64_t micros_since(Clock::time_point start) {
    return static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - start).count()
    );
}

std::uint32_t little(const unsigned char* value, unsigned size) {
    std::uint32_t result = 0;
    for (unsigned i = 0; i < size; ++i)
        result |= static_cast<std::uint32_t>(value[i]) << (i * 8);
    return result;
}

std::FILE* open_binary(const std::string& path) {
#ifdef _WIN32
    return ::_wfopen(std::filesystem::u8path(path).c_str(), L"rb");
#else
    return std::fopen(path.c_str(), "rb");
#endif
}

bool seek_file(std::FILE* file, std::uint64_t offset, int origin) {
#ifdef _WIN32
    return ::_fseeki64(file, static_cast<std::int64_t>(offset), origin) == 0;
#else
    return ::fseeko(file, static_cast<off_t>(offset), origin) == 0;
#endif
}

std::int64_t file_offset(std::FILE* file) {
#ifdef _WIN32
    return ::_ftelli64(file);
#else
    return ::ftello(file);
#endif
}
} // namespace

PreparedPcmSource::PreparedPcmSource(std::string staging_path) :
    staging_path_(std::move(staging_path)) {}

PreparedPcmSource::~PreparedPcmSource() {
    std::error_code ignored;
    std::filesystem::remove(staging_path_, ignored);
}

void PreparedPcmSource::retain_startup_frames(std::uint64_t first, std::uint64_t count) {
    retained_begin_ = kHeaderBytes + first * kPcm24FrameBytes;
    retained_end_ = retained_begin_ + count * kPcm24FrameBytes;
}

void PreparedPcmSource::retain_bytes(std::uint64_t offset, std::span<const std::byte> bytes) {
    const auto end = std::min(offset + bytes.size(), retained_end_);
    if (offset >= retained_end_ || end <= retained_begin_)
        return;
    const std::lock_guard lock(mutex_);
    const auto next = retained_begin_ + retained_.size();
    if (offset > next || end <= next)
        return;
    // The near-cue window and sequential spool may write the same PCM.
    // A later write only extends the contiguous retained bytes.
    const auto slice = bytes.subspan(next - offset, end - next);
    if (retained_.empty())
        retained_.reserve(retained_end_ - retained_begin_);
    retained_.insert(retained_.end(), slice.begin(), slice.end());
}

bool PreparedPcmSource::copy_retained_bytes(
    std::uint64_t offset,
    std::span<std::byte> output
) const {
    if (offset < retained_begin_ || offset + output.size() > retained_end_)
        return false;
    const std::lock_guard lock(mutex_);
    const auto index = offset - retained_begin_;
    if (index + output.size() > retained_.size())
        return false;
    std::copy_n(retained_.data() + index, output.size(), output.data());
    return true;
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
    const auto timing = callbacks.prepared_pcm_timing;
    const auto waiting = timing && !ready() && !finished_;
    const auto start = waiting ? Clock::now() : Clock::time_point{};
    while (!ready() && !finished_ && !cancelled()) {
        // A far seek may wait through thousands of writes. Wake readers when
        // the earliest requested byte arrives, while still checking cancellation.
        if (next_notification_byte_ == 0 || end < next_notification_byte_)
            next_notification_byte_ = end;
        changed_.wait_for(lock, std::chrono::milliseconds(10));
    }
    if (waiting) {
        const auto elapsed = micros_since(start);
        timing->wait_micros += elapsed;
        if (elapsed > timing->longest_wait_micros) {
            timing->longest_wait_micros = elapsed;
            timing->waited_until_byte = end;
        }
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
    Input input(open_binary(resolved_path), &std::fclose);
    if (!input)
        return nullptr;
    // Request each published range in one bulk read. An unbuffered C++
    // filebuf can issue tiny reads, and read-ahead can cache a sparse hole.
    if (preparing_source && std::setvbuf(input.get(), nullptr, _IONBF, 0) != 0)
        throw std::runtime_error("cannot configure progressive PCM reads");
    std::array<unsigned char, kHeaderBytes> header{};
    if (std::fread(header.data(), 1, header.size(), input.get()) != header.size())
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
        if (!seek_file(input.get(), 0, SEEK_END)
            || file_offset(input.get()) < static_cast<std::int64_t>(kHeaderBytes) + bytes)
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
    Input input,
    std::uint32_t bytes,
    unsigned sample_bytes,
    std::shared_ptr<const PreparedPcmSource> preparing_source
) :
    preparing_source_(std::move(preparing_source)), input_(std::move(input)),
    frames_(bytes / (2 * sample_bytes)), sample_bytes_(sample_bytes) {}

void PreparedPcmReader::seek(std::uint64_t frame) {
    cursor_ = std::min(frame, frames_);
}

void PreparedPcmReader::seek_input(std::uint64_t offset) {
    std::clearerr(input_.get());
    if (!seek_file(input_.get(), offset, SEEK_SET))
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
    const auto offset = kHeaderBytes + cursor_ * 2 * sample_bytes_;
    const auto timing = callbacks.prepared_pcm_timing;
    bool retained = false;
    if (preparing_source_) {
        preparing_source_->wait_for_bytes(offset, offset + count, callbacks);
        retained = preparing_source_->copy_retained_bytes(
            offset,
            std::as_writable_bytes(std::span(bytes_).first(count))
        );
    }
    if (retained) {
        if (timing)
            timing->retained_bytes += count;
    } else {
        const auto start = timing ? Clock::now() : Clock::time_point{};
        if (input_offset_ != offset)
            seek_input(offset);
        auto received = std::fread(bytes_.data(), 1, count, input_.get());
        if (received != count && preparing_source_) {
            // Retry at the exact published offset if stdio retained an earlier EOF.
            seek_input(offset);
            received = std::fread(bytes_.data(), 1, count, input_.get());
        }
        if (timing) {
            timing->read_micros += micros_since(start);
            timing->file_bytes += count;
        }
        if (received != count) {
            throw std::runtime_error(
                "cannot read prepared PCM source at frame " + std::to_string(cursor_)
                + " (expected " + std::to_string(count) + " bytes, read " + std::to_string(received)
                + ")"
            );
        }
        input_offset_ = offset + count;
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
