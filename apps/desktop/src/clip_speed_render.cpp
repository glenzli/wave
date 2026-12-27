#include "clip_speed_render.hpp"
#include "echo/audio/offline_render.hpp"
#include "echo/audio/playback.hpp"
#include "wave_recording_controller.hpp"

#include <QCryptographicHash>
#include <QFile>

extern "C" {
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavutil/error.h>
}

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstring>
#include <memory>
#include <stdexcept>

namespace {
constexpr int sample_rate = 48000;
constexpr int channels = 2;
constexpr int frame_block = 4096;
constexpr int frames_per_milli = sample_rate / 1000;

void requireAv(int status) {
    if (status >= 0)
        return;
    std::array<char, AV_ERROR_MAX_STRING_SIZE> text{};
    av_strerror(status, text.data(), text.size());
    throw std::runtime_error(text.data());
}

void checkCancellation(std::stop_token stop) {
    if (stop.stop_requested())
        throw echo::audio::OfflineRenderCancelled();
}

struct GraphDeleter {
    void operator()(AVFilterGraph* graph) const {
        avfilter_graph_free(&graph);
    }
};
struct FrameDeleter {
    void operator()(AVFrame* frame) const {
        av_frame_free(&frame);
    }
};

class TempoFilter {
  public:
    explicit TempoFilter(int percent) {
        if (!graph_ || !input_ || !output_)
            throw std::bad_alloc();
        graph_->nb_threads = 1;
        source_ = node(
            "abuffer",
            "input",
            "sample_rate=48000:sample_fmt=flt:channel_layout=stereo:time_base=1/48000"
        );
        const auto speed =
            QByteArrayLiteral("tempo=") + QByteArray::number(percent / 100.0, 'f', 2);
        auto* tempo = node("atempo", "tempo", speed.constData());
        sink_ = node("abuffersink", "output", nullptr);
        requireAv(avfilter_link(source_, 0, tempo, 0));
        requireAv(avfilter_link(tempo, 0, sink_, 0));
        requireAv(avfilter_graph_config(graph_.get(), nullptr));
        if (av_buffersink_get_format(sink_) != AV_SAMPLE_FMT_FLT
            || av_buffersink_get_sample_rate(sink_) != sample_rate)
            throw std::runtime_error("Tempo filter changed the prepared audio format");
        input_->format = AV_SAMPLE_FMT_FLT;
        input_->sample_rate = sample_rate;
        av_channel_layout_default(&input_->ch_layout, channels);
        input_->nb_samples = frame_block;
        requireAv(av_frame_get_buffer(input_.get(), 0));
    }

    void feed(const float* samples, int frames) {
        input_->nb_samples = frame_block;
        requireAv(av_frame_make_writable(input_.get()));
        std::memcpy(
            input_->data[0],
            samples,
            static_cast<std::size_t>(frames) * channels * sizeof(float)
        );
        input_->nb_samples = frames;
        input_->pts = cursor_;
        cursor_ += frames;
        requireAv(av_buffersrc_write_frame(source_, input_.get()));
    }

    void finishInput() {
        requireAv(av_buffersrc_add_frame_flags(source_, nullptr, 0));
    }

    qint64 writeAvailable(WaveRecordingFile& output, qint64 remaining, std::stop_token stop) {
        qint64 written = 0;
        while (true) {
            checkCancellation(stop);
            const int status = av_buffersink_get_frame(sink_, output_.get());
            if (status == AVERROR(EAGAIN) || status == AVERROR_EOF)
                return written;
            requireAv(status);
            const auto frames = std::min<qint64>(output_->nb_samples, remaining - written);
            if (frames > 0
                && !output.append(
                    QByteArray::fromRawData(
                        reinterpret_cast<const char*>(output_->data[0]),
                        frames * channels * static_cast<qint64>(sizeof(float))
                    )
                )) {
                throw std::runtime_error("Could not write the speed preview");
            }
            written += frames;
            av_frame_unref(output_.get());
        }
    }

  private:
    AVFilterContext* node(const char* filter, const char* name, const char* arguments) {
        const auto* implementation = avfilter_get_by_name(filter);
        if (!implementation)
            throw std::runtime_error("Required FFmpeg audio filter is unavailable");
        AVFilterContext* context = nullptr;
        requireAv(avfilter_graph_create_filter(
            &context,
            implementation,
            name,
            arguments,
            nullptr,
            graph_.get()
        ));
        return context;
    }

    std::unique_ptr<AVFilterGraph, GraphDeleter> graph_{avfilter_graph_alloc()};
    std::unique_ptr<AVFrame, FrameDeleter> input_{av_frame_alloc()}, output_{av_frame_alloc()};
    AVFilterContext* source_ = nullptr;
    AVFilterContext* sink_ = nullptr;
    qint64 cursor_ = 0;
};
} // namespace

QByteArray renderClipSpeed(
    const QString& source,
    const echo::audio::PlaybackAdjustment& adjustment,
    qint64 sourceStartMillis,
    qint64 sourceEndMillis,
    int percent,
    const QString& destination,
    std::stop_token stop
) {
    if (sourceStartMillis < 0 || sourceEndMillis <= sourceStartMillis || percent < 50
        || percent > 200)
        throw std::invalid_argument("Invalid clip speed or source interval");
    const qint64 duration = ((sourceEndMillis - sourceStartMillis) * 100 + percent / 2) / percent;
    if (duration > 3'600'000)
        throw std::invalid_argument("Clip speed preview exceeds one hour");
    const auto first = static_cast<std::uint64_t>(sourceStartMillis) * frames_per_milli;
    const auto last = static_cast<std::uint64_t>(sourceEndMillis) * frames_per_milli;
    auto remaining = duration * frames_per_milli;

    echo::audio::PlaybackSession session(
        source.toStdString(),
        adjustment,
        {
            .apply_output_guard = false,
            .collect_metering = false,
            .offline_buffering = true,
            .fixed_adjustment = true,
        }
    );
    if (session.sample_rate() != sample_rate || session.channel_count() != channels
        || session.output_frame_count() < last)
        throw std::runtime_error("Saved source does not cover the selected clip");
    QAudioFormat format;
    format.setSampleRate(sample_rate);
    format.setChannelCount(channels);
    format.setSampleFormat(QAudioFormat::Float);
    WaveRecordingFile output(destination, format);
    if (!output.open())
        throw std::runtime_error("Could not open the speed preview file");

    TempoFilter filter(percent);
    std::array<float, frame_block * channels> samples{};
    for (std::uint64_t position = 0; position < last;) {
        checkCancellation(stop);
        const auto count = session.read_for_render(
            samples.data(),
            std::min<std::uint64_t>(frame_block, last - position)
        );
        if (count == 0) {
            if (session.is_ended() || session.is_stopped())
                throw std::runtime_error("Saved source ended inside the clip");
            continue;
        }
        const auto next = position + count;
        if (next > first) {
            const auto start = std::max(position, first);
            filter.feed(
                samples.data() + (start - position) * channels,
                static_cast<int>(next - start)
            );
            remaining -= filter.writeAvailable(output, remaining, stop);
        }
        position = next;
    }
    session.stop();
    // Supply the analysis window at the right boundary, then retain the exact
    // authored frame budget in the output rather than the filter's tail.
    if (remaining > 0) {
        samples.fill(0.0F);
        filter.feed(samples.data(), frame_block);
        remaining -= filter.writeAvailable(output, remaining, stop);
    }
    filter.finishInput();
    remaining -= filter.writeAvailable(output, remaining, stop);
    if (remaining != 0 || output.durationMillis() != duration || !output.finish())
        throw std::runtime_error("Pitch-preserving preview did not reach its expected duration");

    QFile candidate(destination);
    if (!candidate.open(QIODevice::ReadOnly))
        throw std::runtime_error("Could not verify the speed preview");
    QCryptographicHash hash(QCryptographicHash::Sha256);
    while (!candidate.atEnd()) {
        checkCancellation(stop);
        const auto bytes = candidate.read(1024 * 1024);
        if (bytes.isEmpty() && candidate.error() != QFile::NoError)
            throw std::runtime_error("Could not read the speed preview");
        hash.addData(bytes);
    }
    return hash.result().toHex();
}
