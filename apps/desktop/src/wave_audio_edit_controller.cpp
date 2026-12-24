#include "wave_audio_edit_controller.hpp"

#include "echo/audio/offline_wav_renderer.hpp"
#include "echo/audio/playback.hpp"
#include "playback_adjustment_projection.hpp"
#include "qt_render_byte_sink.hpp"
#include "rust/cxx.h"
#include "wave_recording_controller.hpp"
#include <chrono>
#include <thread>
#include <vector>

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QtConcurrentRun>

#include <stdexcept>
#include <variant>

namespace {
QString fromRust(const rust::String& value) {
    return QString::fromUtf8(value.data(), static_cast<qsizetype>(value.size()));
}
QVariantMap fromJson(const rust::String& value) {
    return QJsonDocument::fromJson(fromRust(value).toUtf8()).toVariant().toMap();
}
std::string toJson(const QVariantMap& value) {
    return QJsonDocument::fromVariant(value).toJson(QJsonDocument::Compact).toStdString();
}
void renderRange(
    const QString& source,
    const QString& path,
    echo::audio::PlaybackAdjustment adjustment,
    quint64 start,
    quint64 end
) {
    adjustment.trim_start_millis = start;
    adjustment.trim_end_millis = end;
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::NewOnly))
        throw std::runtime_error("cannot open prepared selection");
    QtRenderByteSink sink(file);
    const auto result = echo::audio::OfflineWavRenderer::render(
        source.toStdString(),
        adjustment,
        sink,
        {},
        echo::audio::WavPcmDepth::Pcm24
    );
    if (result.frame_count != (end - start) * 48 || result.sample_rate != 48000
        || result.channel_count != 2 || !file.flush())
        throw std::runtime_error("prepared source does not match the selected time range");
}
void renderUnprocessedRange(
    const QString& source,
    const QString& path,
    quint64 start,
    quint64 end,
    int gain = 0
) {
    echo::audio::PlaybackAdjustment draft;
    draft.equalizer.enabled = false;
    draft.restoration.enabled = false;
    draft.gain_centibels = static_cast<std::int16_t>(gain);
    renderRange(source, path, draft, start, end);
}
// Stream a bounded selection from the linear, effect-processed source.
void renderPinnedRange(
    const QString& source,
    const QString& path,
    const echo::audio::PlaybackAdjustment& adjustment,
    quint64 start,
    quint64 end
) {
    echo::audio::PlaybackSession session(
        source.toStdString(),
        adjustment,
        {.apply_output_guard = false, .collect_metering = false}
    );
    if (session.sample_rate() != 48000 || session.channel_count() != 2
        || session.output_frame_count() < end * 48)
        throw std::runtime_error("prepared clip does not contain the requested linear range");
    QAudioFormat format;
    format.setSampleRate(48000);
    format.setChannelCount(2);
    format.setSampleFormat(QAudioFormat::Float);
    WaveRecordingFile file(path, format);
    if (!file.open())
        throw std::runtime_error("cannot create the selection");
    constexpr size_t chunk = 4096;
    std::vector<float> samples(chunk * 2);
    quint64 position = 0, written = 0;
    const quint64 first = start * 48, last = end * 48;
    while (position < last) {
        const auto count = session.read(samples.data(), chunk);
        if (!count) {
            if (session.is_ended() && session.buffered_frames() == 0)
                break;
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
            continue;
        }
        const auto a = std::max(position, first), b = std::min<quint64>(position + count, last);
        if (b > a) {
            const auto frames = b - a;
            QByteArray bytes(
                reinterpret_cast<const char*>(samples.data() + (a - position) * 2),
                qsizetype(frames * 2 * sizeof(float))
            );
            if (!file.append(bytes))
                throw std::runtime_error("could not write the selection");
            written += frames;
        }
        position += count;
    }
    session.stop();
    if (written != (end - start) * 48 || !file.finish())
        throw std::runtime_error("selection frame count differs");
}
} // namespace

struct WaveAudioEditController::Candidate {
    std::shared_ptr<QTemporaryDir> directory;
    std::variant<
        rust::Box<echo::desktop::WaveAudioEditCandidate>,
        rust::Box<echo::desktop::WaveTimelineEditCandidate>>
        handle;
};

WaveAudioEditController::WaveAudioEditController(QString catalog, QObject* parent) :
    QObject(parent), catalog_(QFileInfo(catalog).absoluteFilePath()) {
    connect(&watcher_, &QFutureWatcher<Result>::finished, this, [this] {
        const auto result = watcher_.result();
        const bool adopted = accepting_ && result.error.isEmpty();
        const bool discarded = stopping_;
        running_ = false;
        accepting_ = false;
        stopping_ = false;
        if (!discarded) {
            error_ = result.error;
            if (adopted) {
                details_.clear();
                candidate_.reset();
                emit accepted(result.data);
            } else if (result.candidate) {
                candidate_ = result.candidate;
                details_ = result.data;
            }
        } else {
            details_.clear();
            candidate_.reset();
        }
        emit stateChanged();
    });
}
WaveAudioEditController::~WaveAudioEditController() {
    watcher_.waitForFinished();
}

void WaveAudioEditController::request(
    const QVariantMap& request,
    const QVariantMap& savedSource,
    const QString& endpoint
) {
    startRequest(request, savedSource, endpoint, {}, {});
}

void WaveAudioEditController::requestPlan(
    const QVariantMap& request,
    const QVariantMap& savedSource,
    const QVariantMap& plan,
    const QString& jobId,
    const QString& endpoint
) {
    startRequest(request, savedSource, endpoint, plan, jobId);
}

void WaveAudioEditController::startRequest(
    const QVariantMap& request,
    const QVariantMap& savedSource,
    const QString& endpoint,
    const QVariantMap& plan,
    const QString& jobId
) {
    if (running_ || accepting_)
        return;
    discard();
    const quint64 start = request.value("start_ms").toULongLong(),
                  end = request.value("end_ms").toULongLong();
    if (end <= start || (plan.isEmpty() && end - start > 60000)) {
        error_ = tr("Select a range of up to 60 seconds.");
        emit stateChanged();
        return;
    }
    // For a waveform, prepare original audio. For a timeline clip, render the
    // exact pinned linear source before taking the requested interval.
    const bool timeline = !request.value("target").toMap().isEmpty();
    std::optional<echo::audio::PlaybackAdjustment> adjustment;
    if (timeline)
        adjustment = PlaybackAdjustmentProjection::fromAssetMap(savedSource);
    if (timeline && !adjustment) {
        error_ = tr("The saved clip processing could not be resolved.");
        emit stateChanged();
        return;
    }
    running_ = true;
    emit stateChanged();
    watcher_.setFuture(
        QtConcurrent::run([catalog = catalog_,
                           request,
                           savedSource,
                           endpoint,
                           start,
                           end,
                           timeline,
                           adjustment,
                           plan,
                           jobId] {
            Result result;
            try {
                const bool planned = !plan.isEmpty();
                const auto check = fromJson(
                    planned ? echo::desktop::audio_edit_timeline_preflight(
                                  catalog.toStdString(),
                                  toJson(request),
                                  toJson(plan)
                              )
                            : echo::desktop::audio_edit_preflight(
                                  catalog.toStdString(),
                                  toJson(request)
                              )
                );
                QString source = check.value("path").toString();
                if (QFileInfo(source).canonicalFilePath()
                    != QFileInfo(savedSource.value("path").toString()).canonicalFilePath())
                    throw std::runtime_error("selection no longer points to the saved source");
                const auto directory = std::make_shared<QTemporaryDir>(
                    QDir::tempPath() + QStringLiteral("/wave-audio-edit-XXXXXX")
                );
                if (!directory->isValid())
                    throw std::runtime_error("candidate directory could not be created");
                const auto input = directory->filePath(QStringLiteral("selection.wav"));
                const auto first = planned ? check.value("start_ms").toULongLong() : start;
                const auto last = planned ? check.value("end_ms").toULongLong() : end;
                if (!planned || check.value("prepare_audio").toBool()) {
                    if (timeline && request.value("adjustment_revision").toLongLong() > 0)
                        renderPinnedRange(source, input, *adjustment, first, last);
                    else
                        renderUnprocessedRange(source, input, first, last);
                }
                const auto hash = check.value("source_blake3").toString().toStdString();
                if (planned) {
                    auto handle = echo::desktop::audio_edit_timeline_prepare(
                        catalog.toStdString(),
                        toJson(request),
                        toJson(plan),
                        input.toStdString(),
                        directory->path().toStdString(),
                        hash,
                        endpoint.toStdString(),
                        jobId.toStdString()
                    );
                    result.data = fromJson(handle->wave_timeline_edit_details());
                    const int gain = result.data.value("gain_delta").toInt();
                    if (gain != 0) {
                        const auto adjusted =
                            directory->filePath(QStringLiteral("gain-preview.wav"));
                        renderUnprocessedRange(
                            result.data.value("edited_path").toString(),
                            adjusted,
                            0,
                            last - first,
                            gain
                        );
                        result.data.insert(QStringLiteral("edited_path"), adjusted);
                    }
                    result.candidate =
                        std::make_shared<Candidate>(Candidate{directory, std::move(handle)});
                } else {
                    auto handle = echo::desktop::audio_edit_generate(
                        catalog.toStdString(),
                        toJson(request),
                        input.toStdString(),
                        directory->path().toStdString(),
                        hash,
                        endpoint.toStdString()
                    );
                    result.data = fromJson(handle->wave_audio_edit_details());
                    result.candidate =
                        std::make_shared<Candidate>(Candidate{directory, std::move(handle)});
                }
            } catch (const std::exception& error) {
                result.error = QString::fromUtf8(error.what());
            }
            return result;
        })
    );
}
void WaveAudioEditController::discard() {
    if (accepting_)
        return;
    if (running_) {
        stopping_ = true;
        emit stateChanged();
        return;
    }
    error_.clear();
    details_.clear();
    candidate_.reset();
    emit stateChanged();
}
void WaveAudioEditController::accept(const QString& placement, const QString& accompanimentName) {
    if (running_ || accepting_ || !candidate_)
        return;
    accepting_ = true;
    error_.clear();
    emit stateChanged();
    watcher_.setFuture(
        QtConcurrent::run(
            [catalog = catalog_, candidate = candidate_, placement, accompanimentName] {
                Result result;
                try {
                    if (const auto* plan =
                            std::get_if<rust::Box<echo::desktop::WaveTimelineEditCandidate>>(
                                &candidate->handle
                            )) {
                        result.data = fromJson(
                            echo::desktop::audio_edit_timeline_accept(
                                catalog.toStdString(),
                                **plan,
                                accompanimentName.toStdString()
                            )
                        );
                    } else {
                        const auto& edit =
                            std::get<rust::Box<echo::desktop::WaveAudioEditCandidate>>(
                                candidate->handle
                            );
                        result.data = fromJson(
                            echo::desktop::audio_edit_accept(
                                catalog.toStdString(),
                                *edit,
                                placement.toStdString(),
                                accompanimentName.toStdString()
                            )
                        );
                    }
                } catch (const std::exception& error) {
                    result.error = QString::fromUtf8(error.what());
                }
                return result;
            }
        )
    );
}
