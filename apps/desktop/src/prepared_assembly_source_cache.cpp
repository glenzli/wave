#include "prepared_assembly_source_cache.hpp"
#include "echo/audio/offline_wav_renderer.hpp"
#include "qt_render_byte_sink.hpp"
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QSaveFile>
#include <QStringView>
#include <filesystem>
#include <stdexcept>
#include <utility>

#ifdef Q_OS_MACOS
#include <CommonCrypto/CommonDigest.h>
#endif

namespace {

class PublishingPcmSink final : public echo::audio::RenderByteSink {
  public:
    PublishingPcmSink(QFile& file, echo::audio::PreparedPcmSource& source, bool sequential = true) :
        file_(file), sink_(file), source_(source), sequential_(sequential) {}

    void write(std::span<const std::byte> bytes) override {
        sink_.write(bytes);
        const auto end = static_cast<std::uint64_t>(file_.pos());
        source_.retain_bytes(end - bytes.size(), bytes);
        if (sequential_)
            source_.publish_bytes(end);
        else if (window_begin_ != 0)
            source_.publish_window(window_begin_, end);
    }

    void seek(std::uint64_t offset) override {
        sink_.seek(offset);
        if (!sequential_)
            window_begin_ = offset;
    }

  private:
    QFile& file_;
    QtRenderByteSink sink_;
    echo::audio::PreparedPcmSource& source_;
    bool sequential_;
    std::uint64_t window_begin_ = 0;
};

} // namespace

QByteArray PreparedAssemblySourceCache::sourceDigest(
    const QString& path,
    const echo::audio::OfflineRenderCallbacks& callbacks
) {
    QFile input(path);
    if (!input.open(QIODevice::ReadOnly))
        throw std::runtime_error(input.errorString().toStdString());
#ifdef Q_OS_MACOS
    // Keep the same content fingerprint and use macOS's system implementation
    // for the large file reads before and after source preparation.
    CC_SHA256_CTX hash;
    CC_SHA256_Init(&hash);
#else
    QCryptographicHash hash(QCryptographicHash::Sha256);
#endif
    while (!input.atEnd()) {
        if (callbacks.cancelled && callbacks.cancelled())
            throw echo::audio::OfflineRenderCancelled();
        const auto bytes = input.read(1024 * 1024);
        if (bytes.isEmpty() && input.error() != QFile::NoError)
            throw std::runtime_error(input.errorString().toStdString());
#ifdef Q_OS_MACOS
        CC_SHA256_Update(&hash, bytes.constData(), static_cast<CC_LONG>(bytes.size()));
#else
        hash.addData(bytes);
#endif
    }
#ifdef Q_OS_MACOS
    QByteArray digest(CC_SHA256_DIGEST_LENGTH, Qt::Uninitialized);
    CC_SHA256_Final(reinterpret_cast<unsigned char*>(digest.data()), &hash);
    return digest;
#else
    return hash.result();
#endif
}

PreparedAssemblySourceCache::PreparedAssemblySourceCache(QString root, QString peerRoot) :
    root_(std::move(root)), peer_root_(std::move(peerRoot)) {}

PreparedAssemblySourceCache::Result PreparedAssemblySourceCache::prepare(
    const QString& source,
    QVariantMap identity,
    const echo::audio::PlaybackAdjustment& adjustment,
    const echo::audio::OfflineRenderCallbacks& callbacks,
    quint64 maximumFrames,
    echo::audio::PreparedPcmSource* preparingSource,
    quint64 startupSourceFrame
) const {
    if (!QDir().mkpath(root_))
        throw std::runtime_error("cannot create prepared source cache");
    identity.remove(QStringLiteral("clipId"));
    QCryptographicHash key(QCryptographicHash::Sha256);
    key.addData(QByteArrayLiteral("echo-prepared-assembly-pcm24-v2"));
    const auto before = sourceDigest(source, callbacks);
    key.addData(before);
    const auto impulsePath =
        identity.value(QStringLiteral("impulseResponsePreparedPath")).toString();
    if (!impulsePath.isEmpty())
        key.addData(sourceDigest(impulsePath, callbacks));
    key.addData(QJsonDocument::fromVariant(identity).toJson(QJsonDocument::Compact));
    const QDir cache(root_);
    const auto stem = QString::fromLatin1(key.result().toHex());
    const auto suffix = QStringLiteral(".wav");
    const auto reuse = [preparingSource](const QString& path) -> Result {
        if (preparingSource)
            preparingSource->finish(path.toStdString());
        return {path, true};
    };
    const auto cached = [&](const QString& path) {
        if (QFileInfo(path).size() > 44)
            return true;
        if (peer_root_.isEmpty())
            return false;
        // Both directories publish only complete entries. Link the inode so
        // each worker can keep or evict its own reference independently.
        const auto peer = QDir(peer_root_).filePath(QFileInfo(path).fileName());
        std::error_code error;
        std::filesystem::create_hard_link(peer.toStdString(), path.toStdString(), error);
        return !error || QFileInfo(path).size() > 44;
    };
    auto path = cache.filePath(stem + suffix);
    // Only atomic, complete writes are admitted. The cache directory is private to this process.
    if (cached(path))
        return reuse(path);
    if (maximumFrames != 0) {
        const auto prefix = stem + QLatin1Char('-');
        path = cache.filePath(prefix + QString::number(maximumFrames) + suffix);
        if (cached(path))
            return reuse(path);
        // A completed render of this exact source and graph can serve a
        // shorter prefix, even if shortening the last clip changed the request.
        for (const auto& root : {root_, peer_root_}) {
            if (root.isEmpty())
                continue;
            const auto entries = QDir(root).entryList(
                {prefix + QLatin1Char('*') + suffix},
                QDir::Files | QDir::NoSymLinks,
                QDir::Unsorted
            );
            for (const auto& name : entries) {
                bool valid = false;
                const auto frames =
                    QStringView(name)
                        .mid(prefix.size(), name.size() - prefix.size() - suffix.size())
                        .toULongLong(&valid);
                auto candidate = cache.filePath(name);
                if (valid && frames > maximumFrames && cached(candidate))
                    return reuse(candidate);
            }
        }
    }
    // The startup window and the complete render address the same file.
    auto render_callbacks = callbacks;
    bool reserved_output = false;
    if (callbacks.reserve_output) {
        render_callbacks.reserve_output = [&](std::uint64_t bytes) {
            if (!reserved_output) {
                callbacks.reserve_output(bytes);
                reserved_output = true;
            }
        };
    }
    const auto render = [&](echo::audio::RenderByteSink& sink) {
        echo::audio::OfflineWavRenderer::prepare_mix_source(
            source.toStdString(),
            adjustment,
            sink,
            maximumFrames,
            render_callbacks
        );
        if (sourceDigest(source, callbacks) != before)
            throw std::runtime_error("audio source changed while preparing the mix");
        if (callbacks.cancelled && callbacks.cancelled())
            throw echo::audio::OfflineRenderCancelled();
    };
    if (preparingSource) {
        const auto& staging_path = preparingSource->staging_path();
        QFile output(QString::fromStdString(staging_path));
        if (!output.open(QIODevice::WriteOnly | QIODevice::NewOnly | QIODevice::Unbuffered))
            throw std::runtime_error(output.errorString().toStdString());
        // The source catalog reserves revision zero for the untouched Original.
        // Keep ordinary short starts on the sequential path.
        if (startupSourceFrame >= 30 * 48000) {
            const bool original =
                identity.value(QStringLiteral("adjustmentRevisionId"), -1).toLongLong() == 0;
            PublishingPcmSink first(output, *preparingSource, false);
            const auto window = echo::audio::OfflineWavRenderer::prepare_mix_window(
                source.toStdString(),
                original ? nullptr : &adjustment,
                first,
                startupSourceFrame,
                maximumFrames,
                render_callbacks
            );
            if (window)
                first.seek(0);
        }
        PublishingPcmSink sink(output, *preparingSource);
        render(sink);
        output.close();
        if (output.error() != QFile::NoError)
            throw std::runtime_error(output.errorString().toStdString());
        // Publish the completed inode without copying it or changing the staging
        // path under a mixer that can still open it for subsequent clips.
        std::error_code error;
        std::filesystem::create_hard_link(staging_path, path.toStdString(), error);
        preparingSource->finish();
        if (error && QFileInfo(path).size() <= 44)
            return {output.fileName(), false};
        return {path, false};
    }
    QSaveFile output(path);
    output.setDirectWriteFallback(false);
    if (!output.open(QIODevice::WriteOnly))
        throw std::runtime_error(output.errorString().toStdString());
    QtRenderByteSink sink(output);
    render(sink);
    if (!output.commit())
        throw std::runtime_error(output.errorString().toStdString());
    return {path, false};
}

void PreparedAssemblySourceCache::trim(quint64 maximumBytes, const QSet<QString>& pinnedPaths) {
    const auto entries =
        QDir(root_).entryInfoList({QStringLiteral("*.wav")}, QDir::Files, QDir::Time);
    quint64 total = 0;
    for (const auto& file : entries)
        total += static_cast<quint64>(file.size());
    for (auto it = entries.crbegin(); it != entries.crend() && total > maximumBytes; ++it) {
        if (!pinnedPaths.contains(it->absoluteFilePath()) && QFile::remove(it->absoluteFilePath()))
            total -= static_cast<quint64>(it->size());
    }
}
