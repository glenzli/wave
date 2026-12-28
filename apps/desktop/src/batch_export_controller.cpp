#include "batch_export_controller.hpp"
#include "audio_export_options.hpp"

#include "desktop_backend.hpp"
#include "playback_adjustment_projection.hpp"
#include "qt_render_byte_sink.hpp"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QMetaObject>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QStandardPaths>
#include <QUuid>

#include <algorithm>
#include <chrono>
#include <stdexcept>
#ifdef Q_OS_UNIX
#include <sys/stat.h>
#endif

#include "echo/audio/offline_flac_renderer.hpp"
#include "echo/audio/offline_wav_renderer.hpp"

namespace {

constexpr int kManifestVersion = 2;
constexpr int kMaximumBatchSize = 10'000;

QString manifest_path(const DesktopBackend& backend) {
    const auto directory = backend.independentEditing()
                               ? QFileInfo(backend.catalogPath()).absolutePath()
                               : QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    return QDir(directory).filePath(QStringLiteral("delivery-queue.json"));
}

bool save_manifest(const QString& path, const QVariantMap& manifest) {
    if (!QDir().mkpath(QFileInfo(path).absolutePath())) {
        return false;
    }
    QSaveFile file(path);
    file.setDirectWriteFallback(false);
    if (!file.open(QIODevice::WriteOnly)) {
        return false;
    }
    const QByteArray payload = QJsonDocument::fromVariant(manifest).toJson(QJsonDocument::Compact);
    if (file.write(payload) != payload.size()) {
        file.cancelWriting();
        return false;
    }
    if (!file.commit())
        return false;
    return QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
}

QVariantMap load_manifest(const QString& path) {
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        return {};
    }
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &error);
    if (error.error != QJsonParseError::NoError || !document.isObject()) {
        return {};
    }
    return document.toVariant().toMap();
}

QString extension_for(const QString& format) {
    return format == QStringLiteral("mp3")       ? QStringLiteral("mp3")
           : format == QStringLiteral("aac_m4a") ? QStringLiteral("m4a")
           : format == QStringLiteral("flac24")  ? QStringLiteral("flac")
                                                 : QStringLiteral("wav");
}

bool supported_format(const QString& format) {
    return format == QStringLiteral("wav_pcm16") || format == QStringLiteral("wav_pcm24")
           || format == QStringLiteral("flac24") || format == QStringLiteral("wav_float32")
           || format == QStringLiteral("mp3") || format == QStringLiteral("aac_m4a");
}

QString display_name(const QVariantMap& asset) {
    const QString caption = asset.value(QStringLiteral("soundCaption")).toString().trimmed();
    if (!caption.isEmpty())
        return caption;
    const QString title = asset.value(QStringLiteral("sourceTitle")).toString().trimmed();
    if (!title.isEmpty())
        return title;
    return QFileInfo(asset.value(QStringLiteral("path")).toString()).completeBaseName();
}

QString safe_stem(const QVariantMap& asset) {
    QString stem = display_name(asset);
    stem.replace(
        QRegularExpression(QStringLiteral("[\\x00-\\x1f/\\\\:*?\"<>|]+")),
        QStringLiteral("-")
    );
    stem = stem.simplified().left(80);
    while (stem.endsWith(u'.') || stem.endsWith(u' '))
        stem.chop(1);
    return stem.isEmpty() ? QStringLiteral("Sound") : stem;
}

QVariantMap snapshot_asset(const QVariantMap& asset) {
    static const QStringList keys{
        QStringLiteral("id"),
        QStringLiteral("path"),
        QStringLiteral("pathStatus"),
        QStringLiteral("soundCaption"),
        QStringLiteral("sourceTitle"),
        QStringLiteral("adjustmentRevision"),
        QStringLiteral("trimStartMillis"),
        QStringLiteral("trimEndMillis"),
        QStringLiteral("fadeInMillis"),
        QStringLiteral("fadeOutMillis"),
        QStringLiteral("fadeInCurve"),
        QStringLiteral("fadeOutCurve"),
        QStringLiteral("gainCentibels"),
        QStringLiteral("lowCutHertz"),
        QStringLiteral("noiseReductionEnabled"),
        QStringLiteral("noiseReductionCentibels"),
        QStringLiteral("noiseReductionSensitivityPercent"),
        QStringLiteral("noiseReductionSmoothingMillis"),
        QStringLiteral("deEsserEnabled"),
        QStringLiteral("deEsserFrequencyHertz"),
        QStringLiteral("deEsserThresholdCentibels"),
        QStringLiteral("deEsserReductionCentibels"),
        QStringLiteral("equalizerBands"),
        QStringLiteral("compressorEnabled"),
        QStringLiteral("compressorThresholdCentibels"),
        QStringLiteral("compressorRatioTenths"),
        QStringLiteral("compressorAttackMillis"),
        QStringLiteral("compressorReleaseMillis"),
        QStringLiteral("compressorMakeupCentibels"),
        QStringLiteral("reverbCharacter"),
        QStringLiteral("reverbEnabled"),
        QStringLiteral("reverbMixPercent"),
        QStringLiteral("reverbPreDelayMillis"),
        QStringLiteral("reverbDecayMillis"),
        QStringLiteral("reverbSizePercent"),
        QStringLiteral("reverbDampingPercent"),
        QStringLiteral("reverbLowCutHertz"),
        QStringLiteral("reverbHighCutHertz"),
        QStringLiteral("reverbDuckingEnabled"),
        QStringLiteral("reverbDuckingAmountPercent"),
        QStringLiteral("reverbDuckingAttackMillis"),
        QStringLiteral("reverbDuckingReleaseMillis"),
        QStringLiteral("spaceMode"),
        QStringLiteral("impulseResponseImportId"),
        QStringLiteral("impulseResponseSourceHash"),
        QStringLiteral("impulseResponsePreparedHash"),
        QStringLiteral("impulseResponsePreparedPath"),
        QStringLiteral("convolutionMixPercent"),
        QStringLiteral("convolutionWetGainCentibels"),
        QStringLiteral("limiterEnabled"),
        QStringLiteral("limiterCeilingCentibels"),
        QStringLiteral("limiterReleaseMillis"),
        QStringLiteral("restorationEnabled"),
        QStringLiteral("dePlosiveEnabled"),
        QStringLiteral("dePlosiveFrequencyHertz"),
        QStringLiteral("dePlosiveSensitivityPercent"),
        QStringLiteral("dePlosiveReductionCentibels"),
        QStringLiteral("dePlosiveReleaseMillis"),
        QStringLiteral("deHumEnabled"),
        QStringLiteral("deHumFundamentalHertz"),
        QStringLiteral("deHumHarmonicCount"),
        QStringLiteral("deHumQualityTenths"),
        QStringLiteral("deHumDepthCentibels"),
        QStringLiteral("deClickEnabled"),
        QStringLiteral("deClickSensitivityPercent"),
        QStringLiteral("deClickMaximumClickMicroseconds"),
        QStringLiteral("deClickRepairPercent"),
        QStringLiteral("channelRepairEnabled"),
        QStringLiteral("channelRepairInvertLeft"),
        QStringLiteral("channelRepairInvertRight"),
        QStringLiteral("channelRepairSwapChannels"),
        QStringLiteral("channelRepairMonoFoldDown"),
        QStringLiteral("channelRepairBalancePercent"),
        QStringLiteral("equalizerEnabled"),
        QStringLiteral("effectChain"),
        QStringLiteral("editSegments"),
        QStringLiteral("effectMasks"),
        QStringLiteral("creativeVfx"),
        QStringLiteral("spectralRepair")
    };
    // Keep every fromAssetMap input, including effect ordering and source-time edits.
    QVariantMap snapshot;
    for (const QString& key : keys) {
        if (asset.contains(key))
            snapshot.insert(key, asset.value(key));
    }
    return snapshot;
}

QString unique_output_path(
    const QString& directory,
    const QString& stem,
    const QString& extension,
    const QSet<QString>& reserved
) {
    const QDir output(directory);
    for (int suffix = 1; suffix < 100'000; ++suffix) {
        const QString name = suffix == 1
                                 ? QStringLiteral("%1.%2").arg(stem, extension)
                                 : QStringLiteral("%1-%2.%3").arg(stem).arg(suffix).arg(extension);
        const QString path = QFileInfo(output.filePath(name)).absoluteFilePath();
        if (!QFileInfo::exists(path) && !QFileInfo(path).isSymLink() && !reserved.contains(path))
            return path;
    }
    throw std::runtime_error("cannot allocate a unique delivery name");
}

QString delivery_identity(const QString& path) {
    const QFileInfo file(path);
    if (!file.isFile() || file.isSymLink())
        return {};
#ifdef Q_OS_UNIX
    struct stat info{};
    if (::stat(QFile::encodeName(path).constData(), &info) == 0 && info.st_ino != 0) {
        return QStringLiteral("file:%1:%2:%3:%4")
            .arg(static_cast<qulonglong>(info.st_dev))
            .arg(static_cast<qulonglong>(info.st_ino))
            .arg(static_cast<qulonglong>(info.st_size))
            .arg(file.lastModified().toMSecsSinceEpoch());
    }
#endif
    QFile handle(path);
    QCryptographicHash hash(QCryptographicHash::Sha256);
    if (!handle.open(QIODevice::ReadOnly) || !hash.addData(&handle))
        return {};
    return QStringLiteral("sha256:") + QString::fromLatin1(hash.result().toHex());
}

QString staged_path(const QVariantMap& item) {
    const auto output = item.value(QStringLiteral("outputPath")).toString();
    const auto path = item.value(QStringLiteral("temporaryPath")).toString();
    const auto prefix = output + QStringLiteral(".echo-partial-");
    if (output.isEmpty() || !path.startsWith(prefix) || path.size() != prefix.size() + 32)
        return {};
    return path;
}

void remove_staged_file(const QVariantMap& item) {
    const auto path = staged_path(item);
    if (!path.isEmpty())
        QFile::remove(path);
}

int completed_items(const QVariantList& items) {
    return static_cast<int>(std::count_if(items.cbegin(), items.cend(), [](const QVariant& entry) {
        return entry.toMap().value(QStringLiteral("state")).toString()
               == QStringLiteral("succeeded");
    }));
}

echo::audio::OfflineRenderResult render_file(
    const QString& source,
    const QString& temporaryPath,
    const echo::audio::AudioExportProfile& profile,
    const echo::audio::PlaybackAdjustment& adjustment,
    const echo::audio::OfflineRenderCallbacks& callbacks,
    const QString& sourceDisclosureComment
) {
    QFile output(temporaryPath);
    if (!output.open(QIODevice::WriteOnly | QIODevice::NewOnly)) {
        throw std::runtime_error(output.errorString().toStdString());
    }
    try {
        QtRenderByteSink sink(output);
        const auto result = echo::audio::AudioExporter::render(
            source.toStdString(),
            adjustment,
            sink,
            profile,
            callbacks,
            sourceDisclosureComment.toStdString()
        );
        if (!output.flush()) {
            throw std::runtime_error(output.errorString().toStdString());
        }
        output.close();
        return result;
    } catch (...) {
        output.close();
        QFile::remove(temporaryPath);
        throw;
    }
}

} // namespace

BatchExportController::BatchExportController(DesktopBackend& backend, QObject* parent) :
    QObject(parent), backend_(backend), manifest_path_(manifest_path(backend)) {
    loadRecoveryManifest();
}

BatchExportController::~BatchExportController() {
    stopWorker();
}

void BatchExportController::start(
    const QVariantList& assets,
    const QUrl& destinationDirectory,
    const QString& format
) {
    if (running_ || recoverable_)
        return;
    if (assets.isEmpty() || assets.size() > kMaximumBatchSize || !supported_format(format)) {
        reject(QStringLiteral("batch export request is invalid"));
        return;
    }
    if (!destinationDirectory.isLocalFile()) {
        reject(QStringLiteral("batch export destination must be a local directory"));
        return;
    }
    QVariantMap options = export_options_;
    options.insert(QStringLiteral("format"), format);
    try {
        AudioExportOptions::profile(options);
    } catch (const std::exception& error) {
        reject(QString::fromUtf8(error.what()));
        return;
    }
    const QFileInfo directory(destinationDirectory.toLocalFile());
    if (!directory.exists() || !directory.isDir() || !directory.isWritable()) {
        reject(QStringLiteral("batch export destination is not writable"));
        return;
    }

    QVariantList items;
    for (const QVariant& value : assets) {
        const QVariantMap asset = value.toMap();
        if (asset.value(QStringLiteral("id")).toString().isEmpty()
            || asset.value(QStringLiteral("pathStatus")).toString() == QStringLiteral("missing")
            || !PlaybackAdjustmentProjection::fromAssetMap(asset).has_value()) {
            continue;
        }
        QVariantMap item;
        item.insert(QStringLiteral("state"), QStringLiteral("pending"));
        item.insert(QStringLiteral("asset"), snapshot_asset(asset));
        item.insert(QStringLiteral("name"), display_name(asset));
        items.append(item);
    }
    if (items.isEmpty()) {
        reject(QStringLiteral("batch export has no available sounds"));
        return;
    }
    QVariantMap manifest{
        {QStringLiteral("version"), kManifestVersion},
        {QStringLiteral("state"), QStringLiteral("active")},
        {QStringLiteral("format"), format},
        {QStringLiteral("exportOptions"), options},
        {QStringLiteral("directory"), directory.absoluteFilePath()},
        {QStringLiteral("items"), items},
    };
    if (!save_manifest(manifest_path_, manifest)) {
        reject(QStringLiteral("batch export recovery state cannot be saved"));
        return;
    }
    startWorker(manifest);
}

void BatchExportController::resume() {
    if (!running_ && recoverable_ && !recovery_manifest_.isEmpty()) {
        startWorker(recovery_manifest_);
    }
}

void BatchExportController::cancel() {
    if (running_ && worker_.joinable())
        worker_.request_stop();
}

void BatchExportController::dismiss() {
    if (running_)
        return;
    const QVariantList items = recovery_manifest_.value(QStringLiteral("items")).toList();
    for (const QVariant& value : items) {
        const QVariantMap item = value.toMap();
        const QString state = item.value(QStringLiteral("state")).toString();
        if (state == QStringLiteral("pending") || state == QStringLiteral("rendering")
            || state == QStringLiteral("publishing") || state == QStringLiteral("failed"))
            remove_staged_file(item);
    }
    recoverable_ = false;
    has_result_ = false;
    error_text_.clear();
    recovery_manifest_.clear();
    QFile::remove(manifest_path_);
    emit stateChanged();
}

void BatchExportController::startWorker(QVariantMap manifest) {
    stopWorker();
    const QString format = manifest.value(QStringLiteral("format")).toString();
    auto options = manifest.value(QStringLiteral("exportOptions")).toMap();
    options.insert(QStringLiteral("format"), format);
    echo::audio::AudioExportProfile profile;
    try {
        profile = AudioExportOptions::profile(options);
    } catch (const std::exception& error) {
        reject(QString::fromUtf8(error.what()));
        return;
    }
    const QString directory = manifest.value(QStringLiteral("directory")).toString();
    QVariantList items = manifest.value(QStringLiteral("items")).toList();
    const int already_completed = completed_items(items);
    const std::uint64_t generation = generation_.fetch_add(1) + 1;
    running_ = true;
    recoverable_ = false;
    has_result_ = false;
    progress_ = items.isEmpty() ? 0.0 : static_cast<qreal>(already_completed) / items.size();
    total_count_ = items.size();
    completed_count_ = already_completed;
    failed_count_ = 0;
    current_name_.clear();
    output_directory_ = directory;
    format_ = format;
    error_text_.clear();
    emit stateChanged();
    emit progressChanged();

    worker_ = std::jthread([this,
                            generation,
                            manifest,
                            items,
                            already_completed,
                            directory,
                            format,
                            profile,
                            includeMemory = options.value(QStringLiteral("includeMemoryInfo"))
                                                .toBool()](std::stop_token stop) mutable {
        int completed = already_completed;
        int failed = 0;
        QString failure;
        QSet<QString> reserved;
        for (const QVariant& value : items) {
            const QString output = value.toMap().value(QStringLiteral("outputPath")).toString();
            if (!output.isEmpty())
                reserved.insert(output);
        }
        auto persist = [&] {
            manifest.insert(QStringLiteral("items"), items);
            return save_manifest(manifest_path_, manifest);
        };
        for (int index = 0; index < items.size(); ++index) {
            QVariantMap item = items[index].toMap();
            QString state = item.value(QStringLiteral("state")).toString();
            if (state == QStringLiteral("succeeded"))
                continue;
            if (stop.stop_requested())
                break;

            const QVariantMap asset = item.value(QStringLiteral("asset")).toMap();
            const QString name = item.value(QStringLiteral("name")).toString();
            QMetaObject::invokeMethod(
                this,
                [this, generation, name] {
                    if (generation_.load() == generation) {
                        current_name_ = name;
                        emit stateChanged();
                    }
                },
                Qt::QueuedConnection
            );
            try {
                const auto adjustment = PlaybackAdjustmentProjection::fromAssetMap(asset);
                if (!adjustment.has_value()) {
                    throw std::runtime_error("saved adjustment is invalid");
                }
                QString output_path = item.value(QStringLiteral("outputPath")).toString();
                QString temporary_path = staged_path(item);
                if (state != QStringLiteral("publishing")) {
                    remove_staged_file(item);
                    if (output_path.isEmpty() || QFileInfo::exists(output_path)
                        || QFileInfo(output_path).isSymLink()) {
                        output_path = unique_output_path(
                            directory,
                            safe_stem(asset),
                            extension_for(format),
                            reserved
                        );
                    }
                    reserved.insert(output_path);
                    temporary_path = output_path + QStringLiteral(".echo-partial-")
                                     + QUuid::createUuid().toString(QUuid::Id128);
                    item.insert(
                        QStringLiteral("sourceDisclosureComment"),
                        backend_.exportSourceDisclosure(
                            asset.value(QStringLiteral("id")).toString()
                        )
                    );
                    item.insert(QStringLiteral("state"), QStringLiteral("rendering"));
                    item.insert(QStringLiteral("outputPath"), output_path);
                    item.insert(QStringLiteral("temporaryPath"), temporary_path);
                    items[index] = item;
                    if (!persist()) {
                        throw std::runtime_error("cannot save delivery recovery state");
                    }
                    auto last_progress = std::chrono::steady_clock::now() - std::chrono::seconds(1);
                    auto delivery_profile = profile;
                    if (includeMemory)
                        AudioExportOptions::attachMemory(
                            delivery_profile,
                            backend_.exportMemoryInfo(
                                asset.value(QStringLiteral("id")).toString(),
                                false
                            )
                        );
                    const auto result = render_file(
                        asset.value(QStringLiteral("path")).toString(),
                        temporary_path,
                        delivery_profile,
                        *adjustment,
                        {
                            .cancelled = [&stop] { return stop.stop_requested(); },
                            .progress =
                                [this,
                                 generation,
                                 finished = completed + failed,
                                 total = items.size(),
                                 &last_progress](double value) {
                                    const auto now = std::chrono::steady_clock::now();
                                    if (value < 1.0
                                        && now - last_progress < std::chrono::milliseconds(80))
                                        return;
                                    last_progress = now;
                                    const double batch_progress =
                                        (static_cast<double>(finished) + value)
                                        / static_cast<double>(total);
                                    QMetaObject::invokeMethod(
                                        this,
                                        [this, generation, batch_progress] {
                                            if (generation_.load() == generation) {
                                                progress_ = batch_progress;
                                                emit progressChanged();
                                            }
                                        },
                                        Qt::QueuedConnection
                                    );
                                },
                        },
                        item.value(QStringLiteral("sourceDisclosureComment")).toString()
                    );
                    if (stop.stop_requested())
                        throw echo::audio::OfflineRenderCancelled();
                    const auto identity = delivery_identity(temporary_path);
                    if (identity.isEmpty())
                        throw std::runtime_error("cannot verify the staged export");
                    item.insert(QStringLiteral("state"), QStringLiteral("publishing"));
                    item.insert(QStringLiteral("fileIdentity"), identity);
                    item.insert(
                        QStringLiteral("frameCount"),
                        static_cast<qulonglong>(result.frame_count)
                    );
                    item.insert(
                        QStringLiteral("sizeBytes"),
                        static_cast<qulonglong>(result.size_bytes)
                    );
                    item.insert(
                        QStringLiteral("sampleRate"),
                        static_cast<quint32>(result.sample_rate)
                    );
                    item.insert(
                        QStringLiteral("channelCount"),
                        static_cast<quint32>(result.channel_count)
                    );
                    item.insert(QStringLiteral("bitDepth"), static_cast<quint16>(result.bit_depth));
                    item.insert(QStringLiteral("integratedLufs"), result.integrated_lufs);
                    item.insert(QStringLiteral("truePeakDbtp"), result.true_peak_dbtp);
                    items[index] = item;
                    if (!persist())
                        throw std::runtime_error("cannot save rendered delivery state");
                }
                const auto identity = item.value(QStringLiteral("fileIdentity")).toString();
                if (QFileInfo::exists(temporary_path)) {
                    if (stop.stop_requested())
                        throw echo::audio::OfflineRenderCancelled();
                    if (identity.isEmpty() || delivery_identity(temporary_path) != identity)
                        throw std::runtime_error(
                            "staged delivery no longer matches its recovery record"
                        );
                    if (const auto error = backend_.validateExportDestination(output_path);
                        !error.isEmpty())
                        throw std::runtime_error(error.toStdString());
                    if (!QFile::rename(temporary_path, output_path)) {
                        if (QFileInfo::exists(output_path) || QFileInfo(output_path).isSymLink())
                            throw std::runtime_error(tr("The name %1 is now in use. Continue to "
                                                        "export with an available name.")
                                                         .arg(QFileInfo(output_path).fileName())
                                                         .toStdString());
                        throw std::runtime_error("cannot publish the rendered file");
                    }
                }
                // After publication, cancellation preserves the completed file and its receipt.
                if (identity.isEmpty() || delivery_identity(output_path) != identity)
                    throw std::runtime_error("published delivery could not be verified");
                const QString publication_error = backend_.recordRenderExport(
                    asset.value(QStringLiteral("id")).toString(),
                    asset.value(QStringLiteral("adjustmentRevision")).toLongLong(),
                    output_path,
                    format,
                    item.value(QStringLiteral("sampleRate")).toUInt(),
                    item.value(QStringLiteral("channelCount")).toUInt(),
                    static_cast<quint16>(item.value(QStringLiteral("bitDepth")).toUInt()),
                    item.value(QStringLiteral("frameCount")).toULongLong(),
                    item.value(QStringLiteral("sizeBytes")).toULongLong(),
                    item.value(QStringLiteral("integratedLufs")).toFloat(),
                    item.value(QStringLiteral("truePeakDbtp")).toFloat(),
                    item.value(QStringLiteral("sourceDisclosureComment")).toString(),
                    true
                );
                if (!publication_error.isEmpty() && failure.isEmpty())
                    failure = publication_error;
                item.insert(QStringLiteral("state"), QStringLiteral("succeeded"));
                item.remove(QStringLiteral("temporaryPath"));
                ++completed;
            } catch (const echo::audio::OfflineRenderCancelled&) {
                remove_staged_file(item);
                item.remove(QStringLiteral("temporaryPath"));
                item.insert(QStringLiteral("state"), QStringLiteral("pending"));
            } catch (const std::exception& error) {
                qWarning("batch export item failed: %s", error.what());
                remove_staged_file(item);
                item.remove(QStringLiteral("temporaryPath"));
                item.insert(QStringLiteral("state"), QStringLiteral("failed"));
                if (failure.isEmpty())
                    failure =
                        tr("Could not export %1. %2").arg(name, QString::fromUtf8(error.what()));
                ++failed;
            }
            items[index] = item;
            persist();
            QMetaObject::invokeMethod(
                this,
                [this, generation, completed, failed] {
                    if (generation_.load() == generation) {
                        completed_count_ = completed;
                        failed_count_ = failed;
                        emit stateChanged();
                    }
                },
                Qt::QueuedConnection
            );
            if (stop.stop_requested())
                break;
        }

        const bool unfinished = completed != items.size();
        manifest.insert(
            QStringLiteral("state"),
            unfinished ? QStringLiteral("paused") : QStringLiteral("completed")
        );
        manifest.insert(QStringLiteral("error"), failure);
        manifest.insert(QStringLiteral("items"), items);
        if (unfinished)
            save_manifest(manifest_path_, manifest);
        else
            QFile::remove(manifest_path_);

        QMetaObject::invokeMethod(
            this,
            [this, generation, manifest, completed, failed, unfinished, failure] {
                if (generation_.load() != generation)
                    return;
                running_ = false;
                recoverable_ = unfinished;
                has_result_ = !unfinished;
                progress_ = unfinished ? progress_ : 1.0;
                completed_count_ = completed;
                failed_count_ = failed;
                error_text_ = failure;
                current_name_.clear();
                recovery_manifest_ = unfinished ? manifest : QVariantMap{};
                emit progressChanged();
                emit stateChanged();
            },
            Qt::QueuedConnection
        );
    });
}

void BatchExportController::loadRecoveryManifest() {
    QVariantMap manifest = load_manifest(manifest_path_);
    if (manifest.value(QStringLiteral("version")).toInt() != kManifestVersion
        || !supported_format(manifest.value(QStringLiteral("format")).toString())
        || manifest.value(QStringLiteral("items")).toList().isEmpty()) {
        QFile::remove(manifest_path_);
        return;
    }
    QVariantList items = manifest.value(QStringLiteral("items")).toList();
    int completed = 0;
    int failed = 0;
    for (int index = 0; index < items.size(); ++index) {
        QVariantMap item = items[index].toMap();
        QString state = item.value(QStringLiteral("state")).toString();
        if (state == QStringLiteral("running") || state == QStringLiteral("rendering")) {
            state = QStringLiteral("pending");
            item.insert(QStringLiteral("state"), state);
            items[index] = item;
        }
        if (state == QStringLiteral("succeeded"))
            ++completed;
        if (state == QStringLiteral("failed"))
            ++failed;
    }
    manifest.insert(QStringLiteral("state"), QStringLiteral("paused"));
    manifest.insert(QStringLiteral("items"), items);
    recovery_manifest_ = manifest;
    recoverable_ = true;
    total_count_ = items.size();
    completed_count_ = completed;
    failed_count_ = failed;
    output_directory_ = manifest.value(QStringLiteral("directory")).toString();
    format_ = manifest.value(QStringLiteral("format")).toString();
    error_text_ = manifest.value(QStringLiteral("error")).toString();
    progress_ = total_count_ == 0 ? 0.0 : static_cast<qreal>(completed + failed) / total_count_;
}

void BatchExportController::stopWorker() {
    if (!worker_.joinable())
        return;
    worker_.request_stop();
    worker_.join();
}

void BatchExportController::reject(const QString& message) {
    error_text_ = message;
    has_result_ = false;
    emit stateChanged();
}

bool BatchExportController::running() const {
    return running_;
}
bool BatchExportController::recoverable() const {
    return recoverable_;
}
bool BatchExportController::hasResult() const {
    return has_result_;
}
qreal BatchExportController::progress() const {
    return progress_;
}
int BatchExportController::totalCount() const {
    return total_count_;
}
int BatchExportController::completedCount() const {
    return completed_count_;
}
int BatchExportController::failedCount() const {
    return failed_count_;
}
QString BatchExportController::currentName() const {
    return current_name_;
}
QString BatchExportController::outputDirectory() const {
    return output_directory_;
}
QString BatchExportController::format() const {
    return format_;
}
QString BatchExportController::errorText() const {
    return error_text_;
}
