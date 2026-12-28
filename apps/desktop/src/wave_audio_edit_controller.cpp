#include "wave_audio_edit_controller.hpp"

#include "desktop_backend.hpp"
#include "echo/audio/offline_wav_renderer.hpp"
#include "echo/audio/playback.hpp"
#include "playback_adjustment_projection.hpp"
#include "qt_render_byte_sink.hpp"
#include "rust/cxx.h"
#include "wave_recording_controller.hpp"
#include <algorithm>
#include <vector>

#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QtConcurrentRun>

#include <stdexcept>
#include <utility>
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

QVariantMap
proposedMix(QVariantMap assembly, const QVariantMap& projection, const QVariantList& replacements) {
    if (assembly.value("id") != projection.value("project_id")
        || assembly.value("revisionId").toLongLong()
               != projection.value("revision_id").toLongLong())
        return {};

    auto tracks = assembly.value("tracks").toList();
    const auto pinKey = [](const QVariantMap& clip) {
        return qMakePair(
            clip.value("assetId").toString(),
            clip.value("adjustmentRevisionId").toLongLong()
        );
    };
    QHash<QString, QVariantMap> byClip;
    for (const auto& entry : assembly.value("clipSources").toList())
        byClip.insert(entry.toMap().value("clipId").toString(), entry.toMap());
    QHash<QPair<QString, qint64>, QVariantMap> byPin;
    for (const auto& strip : std::as_const(tracks)) {
        for (const auto& entry : strip.toMap().value("clips").toList()) {
            const auto clip = entry.toMap();
            const auto source = byClip.value(clip.value("id").toString());
            if (!source.isEmpty())
                byPin.insert(pinKey(clip), source);
        }
    }
    QHash<QString, QVariantList> patches;
    for (const auto& entry : projection.value("tracks").toList()) {
        const auto patch = entry.toMap();
        patches.insert(patch.value("track_id").toString(), patch.value("clips").toList());
    }
    QHash<QString, QVariantMap> candidateSources;
    for (const auto& entry : replacements)
        candidateSources.insert(entry.toMap().value("clipId").toString(), entry.toMap());

    QVariantList sources;
    for (auto& entry : tracks) {
        auto strip = entry.toMap();
        const auto trackId = strip.value("id").toString();
        if (patches.contains(trackId)) {
            strip.insert(QStringLiteral("clips"), patches.take(trackId));
            entry = strip;
        }
        for (const auto& value : strip.value("clips").toList()) {
            const auto clip = value.toMap();
            const auto id = clip.value("id").toString();
            auto source =
                candidateSources.contains(id) ? candidateSources.take(id) : byClip.value(id);
            // Splitting a clip changes its ID and preserves the saved asset/revision pin.
            if (source.isEmpty())
                source = byPin.value(pinKey(clip));
            if (source.isEmpty() || id.isEmpty())
                return {};
            source.insert(QStringLiteral("clipId"), id);
            sources.append(std::move(source));
        }
    }
    if (!patches.isEmpty() || !candidateSources.isEmpty())
        return {};
    assembly.insert(QStringLiteral("tracks"), tracks);
    assembly.insert(QStringLiteral("clipSources"), sources);
    return assembly;
}

std::vector<std::uint32_t> dialogueIndices(const QVariantList& indices) {
    std::vector<std::uint32_t> selected;
    selected.reserve(static_cast<std::size_t>(indices.size()));
    for (const auto& index : indices) {
        bool ok = false;
        const auto value = index.toUInt(&ok);
        if (!ok)
            return {};
        selected.push_back(value);
    }
    return selected;
}

void renderRange(
    const QString& source,
    const QString& path,
    echo::audio::PlaybackAdjustment adjustment,
    quint64 start,
    quint64 end,
    const std::atomic_bool* stop
) {
    adjustment.trim_start_millis = start;
    adjustment.trim_end_millis = end;
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::NewOnly))
        throw std::runtime_error("cannot open prepared selection");
    QtRenderByteSink sink(file);
    // Selection audio has the canonical private PCM layout. It does not
    // need loudness analysis or a buffer paced for the playback device.
    echo::audio::OfflineWavRenderer::prepare_mix_source(
        source.toStdString(),
        adjustment,
        sink,
        0,
        {.cancelled = [stop] { return stop && stop->load(); }}
    );
    constexpr quint64 headerBytes = 44, bytesPerFrame = 6, framesPerMillis = 48;
    if (!file.flush()
        || file.size()
               != static_cast<qint64>(
                   headerBytes + (end - start) * framesPerMillis * bytesPerFrame
               ))
        throw std::runtime_error("prepared source does not match the selected time range");
}
void renderUnprocessedRange(
    const QString& source,
    const QString& path,
    quint64 start,
    quint64 end,
    int gain = 0,
    const std::atomic_bool* stop = nullptr
) {
    echo::audio::PlaybackAdjustment draft;
    draft.equalizer.enabled = false;
    draft.restoration.enabled = false;
    draft.gain_centibels = static_cast<std::int16_t>(gain);
    renderRange(source, path, draft, start, end, stop);
}
// Stream a bounded selection from the linear, effect-processed source.
void renderPinnedRange(
    const QString& source,
    const QString& path,
    const echo::audio::PlaybackAdjustment& adjustment,
    quint64 start,
    quint64 end,
    const std::atomic_bool* stop = nullptr
) {
    echo::audio::PlaybackSession session(
        source.toStdString(),
        adjustment,
        {.apply_output_guard = false,
         .collect_metering = false,
         .offline_buffering = true,
         .fixed_adjustment = true}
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
        if (stop && stop->load())
            throw echo::audio::OfflineRenderCancelled();
        const auto count = session.read_for_render(samples.data(), chunk);
        if (!count) {
            if (session.is_stopped() || (session.is_ended() && session.buffered_frames() == 0))
                break;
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

struct TimelinePreview {
    std::shared_ptr<QTemporaryDir> directory;
    rust::Box<echo::desktop::WaveTimelineEditCandidate> candidate;
    QVariantMap details;
};

TimelinePreview prepareTimeline(
    const QString& catalog,
    const QVariantMap& request,
    const QVariantMap& savedSource,
    const QVariantMap& plan,
    const QVariantMap& savedAssembly,
    const QString& jobId,
    const QString& endpoint,
    const std::atomic_bool* dialogueStop = nullptr,
    const QString& reviewId = {}
) {
    const bool dialogue = dialogueStop != nullptr;
    const auto check = fromJson(
        echo::desktop::audio_edit_timeline_preflight(
            catalog.toStdString(),
            toJson(request),
            toJson(plan),
            dialogue
        )
    );
    const auto source = check.value("path").toString();
    if (QFileInfo(source).canonicalFilePath()
        != QFileInfo(savedSource.value("path").toString()).canonicalFilePath())
        throw std::runtime_error("selection no longer points to the saved source");
    const auto directory = std::make_shared<QTemporaryDir>(
        QDir::tempPath() + QStringLiteral("/wave-audio-edit-XXXXXX")
    );
    if (!directory->isValid())
        throw std::runtime_error("candidate directory could not be created");
    const auto input = directory->filePath(QStringLiteral("selection.wav"));
    const auto first = check.value("start_ms").toULongLong();
    const auto last = check.value("end_ms").toULongLong();
    if (check.value("prepare_audio").toBool()) {
        if (dialogue || request.value("adjustment_revision").toLongLong() > 0) {
            const auto adjustment = PlaybackAdjustmentProjection::fromAssetMap(savedSource);
            if (!adjustment)
                throw std::runtime_error("the saved clip processing could not be resolved");
            renderPinnedRange(source, input, *adjustment, first, last, dialogueStop);
        } else {
            renderUnprocessedRange(source, input, first, last, 0, dialogueStop);
        }
    }
    auto handle = echo::desktop::audio_edit_timeline_prepare(
        catalog.toStdString(),
        toJson(request),
        toJson(plan),
        input.toStdString(),
        directory->path().toStdString(),
        check.value("source_blake3").toString().toStdString(),
        endpoint.toStdString(),
        jobId.toStdString(),
        dialogue,
        reviewId.toStdString()
    );
    auto details = fromJson(handle->wave_timeline_edit_details());
    const auto preview = check.value("mix_preview").toMap();
    if (!preview.isEmpty()) {
        QVariantList replacements;
        const auto replaced = preview.value("replacement_clip_id").toString();
        if (!replaced.isEmpty())
            replacements.append(
                DesktopBackend::assemblyClipSourceForQml(
                    handle->wave_timeline_edit_mix_source(replaced.toStdString())
                )
            );
        const auto material = preview.value("material_clip_id").toString();
        if (!material.isEmpty())
            replacements.append(
                DesktopBackend::assemblyClipSourceForQml(
                    handle->wave_timeline_edit_material_mix_source(material.toStdString())
                )
            );
        auto mix = proposedMix(savedAssembly, preview, replacements);
        if (mix.isEmpty())
            details.insert(
                QStringLiteral("mix_audition_error"),
                QCoreApplication::translate(
                    "WaveAudioEditController",
                    "The project mix could not be prepared for audition."
                )
            );
        else
            details.insert(QStringLiteral("proposed_mix"), std::move(mix));
    }
    const int gain = details.value("gain_delta").toInt();
    if (gain != 0 && !dialogue) {
        const auto adjusted = directory->filePath(QStringLiteral("gain-preview.wav"));
        renderUnprocessedRange(
            details.value("edited_path").toString(),
            adjusted,
            0,
            last - first,
            gain
        );
        details.insert(QStringLiteral("edited_path"), adjusted);
    }
    return {directory, std::move(handle), std::move(details)};
}
} // namespace

struct WaveAudioEditController::Candidate {
    std::vector<std::shared_ptr<QTemporaryDir>> directories;
    std::variant<
        rust::Box<echo::desktop::WaveAudioEditCandidate>,
        rust::Box<echo::desktop::WaveTimelineEditCandidate>,
        rust::Box<echo::desktop::WaveDialogueCandidates>>
        handle;
};

WaveAudioEditController::WaveAudioEditController(QString catalog, QObject* parent) :
    QObject(parent), catalog_(QFileInfo(catalog).absoluteFilePath()) {
    connect(&watcher_, &QFutureWatcher<Result>::finished, this, [this] {
        const auto result = watcher_.result();
        const bool adopted = accepting_ && result.error.isEmpty();
        const bool kept = keeping_ && result.error.isEmpty();
        const bool discarded = stopping_;
        running_ = false;
        accepting_ = false;
        keeping_ = false;
        stopping_ = false;
        dialogue_stop_.reset();
        if (!discarded) {
            error_ = result.error;
            if (adopted) {
                details_.clear();
                candidate_.reset();
                emit accepted(result.data);
            } else if (kept) {
                details_.clear();
                candidate_.reset();
                emit dialogueReviewKept();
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
    if (dialogue_stop_)
        dialogue_stop_->store(true);
    watcher_.waitForFinished();
}

void WaveAudioEditController::request(
    const QVariantMap& request,
    const QVariantMap& savedSource,
    const QString& endpoint
) {
    startRequest(request, savedSource, endpoint, {}, {}, {});
}

void WaveAudioEditController::requestPlan(
    const QVariantMap& request,
    const QVariantMap& savedSource,
    const QVariantMap& plan,
    const QVariantMap& savedAssembly,
    const QString& jobId,
    const QString& endpoint
) {
    startRequest(request, savedSource, endpoint, plan, savedAssembly, jobId);
}

void WaveAudioEditController::startRequest(
    const QVariantMap& request,
    const QVariantMap& savedSource,
    const QString& endpoint,
    const QVariantMap& plan,
    const QVariantMap& savedAssembly,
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
                           savedAssembly,
                           jobId] {
            Result result;
            try {
                if (!plan.isEmpty()) {
                    auto prepared = prepareTimeline(
                        catalog,
                        request,
                        savedSource,
                        plan,
                        savedAssembly,
                        jobId,
                        endpoint
                    );
                    result.data = std::move(prepared.details);
                    result.candidate = std::make_shared<Candidate>(
                        Candidate{{prepared.directory}, std::move(prepared.candidate)}
                    );
                    return result;
                }
                const auto check = fromJson(
                    echo::desktop::audio_edit_preflight(catalog.toStdString(), toJson(request))
                );
                const auto source = check.value("path").toString();
                if (QFileInfo(source).canonicalFilePath()
                    != QFileInfo(savedSource.value("path").toString()).canonicalFilePath())
                    throw std::runtime_error("selection no longer points to the saved source");
                const auto directory = std::make_shared<QTemporaryDir>(
                    QDir::tempPath() + QStringLiteral("/wave-audio-edit-XXXXXX")
                );
                if (!directory->isValid())
                    throw std::runtime_error("candidate directory could not be created");
                const auto input = directory->filePath(QStringLiteral("selection.wav"));
                if (timeline && request.value("adjustment_revision").toLongLong() > 0)
                    renderPinnedRange(source, input, *adjustment, start, end);
                else
                    renderUnprocessedRange(source, input, start, end);
                auto handle = echo::desktop::audio_edit_generate(
                    catalog.toStdString(),
                    toJson(request),
                    input.toStdString(),
                    directory->path().toStdString(),
                    check.value("source_blake3").toString().toStdString(),
                    endpoint.toStdString()
                );
                result.data = fromJson(handle->wave_audio_edit_details());
                result.candidate =
                    std::make_shared<Candidate>(Candidate{{directory}, std::move(handle)});
            } catch (const std::exception& error) {
                result.error = QString::fromUtf8(error.what());
            }
            return result;
        })
    );
}
bool WaveAudioEditController::requestDialogue(
    const QVariantList& jobs,
    const QVariantMap& savedAssembly,
    const QString& endpoint,
    const QString& reviewId
) {
    if (running_ || accepting_ || jobs.isEmpty() || jobs.size() > 24)
        return false;
    discard();
    dialogue_stop_ = std::make_shared<std::atomic_bool>(false);
    running_ = true;
    emit stateChanged();
    watcher_.setFuture(
        QtConcurrent::run(
            [catalog = catalog_, jobs, savedAssembly, endpoint, reviewId, stop = dialogue_stop_] {
                Result result;
                QVariantList rows;
                std::vector<std::shared_ptr<QTemporaryDir>> directories;
                auto batch = echo::desktop::wave_dialogue_candidates();
                QString lastError;
                for (const auto& jobValue : jobs) {
                    if (stop->load())
                        return result;
                    const auto job = jobValue.toMap();
                    const auto request = job.value("request").toMap();
                    const auto clipId = request.value("target").toMap().value("clip_id");
                    QVariantMap row{{"clip_id", clipId}};
                    QElapsedTimer preparation;
                    preparation.start();
                    try {
                        auto prepared = prepareTimeline(
                            catalog,
                            request,
                            job.value("source").toMap(),
                            job.value("plan").toMap(),
                            savedAssembly,
                            job.value("jobId").toString(),
                            endpoint,
                            stop.get(),
                            reviewId
                        );
                        batch->wave_dialogue_push(std::move(prepared.candidate));
                        row = std::move(prepared.details);
                        row.insert(QStringLiteral("clip_id"), clipId);
                        row.insert(
                            QStringLiteral("batch_index"),
                            static_cast<int>(directories.size())
                        );
                        directories.push_back(std::move(prepared.directory));
                    } catch (const std::exception& error) {
                        lastError = QString::fromUtf8(error.what());
                        row.insert(QStringLiteral("error"), lastError);
                    }
                    const auto plan = job.value("plan").toMap();
                    row.insert(QStringLiteral("start_ms"), plan.value("start_ms"));
                    row.insert(QStringLiteral("end_ms"), plan.value("end_ms"));
                    row.insert(QStringLiteral("preparation_ms"), preparation.elapsed());
                    rows.append(std::move(row));
                }
                if (directories.empty()) {
                    result.error = lastError;
                    return result;
                }
                result.data.insert(QStringLiteral("dialogue_rows"), rows);
                result.candidate = std::make_shared<Candidate>(
                    Candidate{std::move(directories), std::move(batch)}
                );
                return result;
            }
        )
    );
    return true;
}

QString WaveAudioEditController::savedDialogueReview(const QString& reviewId) const {
    try {
        return fromRust(
            echo::desktop::audio_edit_dialogue_review_state(
                catalog_.toStdString(),
                reviewId.toStdString()
            )
        );
    } catch (const std::exception& error) {
        qWarning("cannot restore the pending dialogue review: %s", error.what());
        return QStringLiteral("{}");
    }
}

bool WaveAudioEditController::keepDialogueReview(
    const QString& reviewId,
    const QVariantMap& state
) {
    if (running_ || accepting_ || !candidate_
        || !std::holds_alternative<rust::Box<echo::desktop::WaveDialogueCandidates>>(
            candidate_->handle
        ))
        return false;
    keeping_ = running_ = true;
    error_.clear();
    emit stateChanged();
    watcher_.setFuture(QtConcurrent::run([catalog = catalog_, reviewId, state, saved = candidate_] {
        Result result;
        try {
            std::get<rust::Box<echo::desktop::WaveDialogueCandidates>>(saved->handle)
                ->wave_dialogue_keep(catalog.toStdString(), reviewId.toStdString(), toJson(state));
        } catch (const std::exception& error) {
            qWarning("cannot keep the pending dialogue review: %s", error.what());
            result.error = tr("The review could not be saved for later.");
        }
        return result;
    }));
    return true;
}

void WaveAudioEditController::forgetDialogueReview(const QString& reviewId) const {
    try {
        echo::desktop::audio_edit_dialogue_forget(catalog_.toStdString(), reviewId.toStdString());
    } catch (const std::exception& error) {
        qWarning("cannot release the pending dialogue review: %s", error.what());
    }
}

bool WaveAudioEditController::acceptDialogue(const QVariantList& indices) {
    if (running_ || accepting_ || !candidate_ || indices.isEmpty()
        || !std::holds_alternative<rust::Box<echo::desktop::WaveDialogueCandidates>>(
            candidate_->handle
        ))
        return false;
    auto selected = dialogueIndices(indices);
    if (selected.empty())
        return false;
    accepting_ = true;
    error_.clear();
    emit stateChanged();
    watcher_.setFuture(
        QtConcurrent::run(
            [catalog = catalog_, candidate = candidate_, selected = std::move(selected)] {
                Result result;
                try {
                    result.data = fromJson(
                        echo::desktop::audio_edit_dialogue_accept(
                            catalog.toStdString(),
                            *std::get<rust::Box<echo::desktop::WaveDialogueCandidates>>(
                                candidate->handle
                            ),
                            rust::Slice<const std::uint32_t>(selected.data(), selected.size())
                        )
                    );
                } catch (const std::exception& error) {
                    result.error = QString::fromUtf8(error.what());
                }
                return result;
            }
        )
    );
    return true;
}

QVariantMap WaveAudioEditController::dialoguePreview(
    const QVariantList& indices,
    const QVariantMap& savedAssembly
) const {
    const auto genericError =
        QVariantMap{{"error", tr("The project mix could not be prepared for audition.")}};
    if (running_ || accepting_ || !candidate_)
        return genericError;
    const auto* batch =
        std::get_if<rust::Box<echo::desktop::WaveDialogueCandidates>>(&candidate_->handle);
    const auto selected = dialogueIndices(indices);
    if (!batch || selected.empty())
        return genericError;
    try {
        const auto projection = fromJson(
            echo::desktop::audio_edit_dialogue_preview(
                catalog_.toStdString(),
                **batch,
                rust::Slice<const std::uint32_t>(selected.data(), selected.size())
            )
        );
        QVariantList replacements;
        for (const auto& value : projection.value("replacements").toList()) {
            const auto slot = value.toMap();
            replacements.append(
                DesktopBackend::assemblyClipSourceForQml((*batch)->wave_dialogue_mix_source(
                    slot.value("index").toUInt(),
                    slot.value("clip_id").toString().toStdString()
                ))
            );
        }
        const auto mix = proposedMix(savedAssembly, projection, replacements);
        if (!mix.isEmpty())
            return {{"proposed_mix", mix}};
    } catch (const std::exception& error) {
        return {{"error", QString::fromUtf8(error.what())}};
    }
    return genericError;
}

void WaveAudioEditController::discard() {
    if (accepting_ || keeping_)
        return;
    if (running_) {
        stopping_ = true;
        if (dialogue_stop_)
            dialogue_stop_->store(true);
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
    if (std::holds_alternative<rust::Box<echo::desktop::WaveDialogueCandidates>>(
            candidate_->handle
        ))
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
