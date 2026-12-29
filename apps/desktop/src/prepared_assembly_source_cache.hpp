//! Session-owned, content-addressed rendered sources; shared by mix previews and exports.
#pragma once
#include "echo/audio/adjustment.hpp"
#include "echo/audio/offline_render.hpp"
#include "echo/audio/prepared_pcm_source.hpp"
#include <QSet>
#include <QString>
#include <QVariantMap>

class PreparedAssemblySourceCache {
  public:
    explicit PreparedAssemblySourceCache(QString root, QString peerRoot = {});
    struct Result {
        QString path;
        bool reused = false;
    };
    static QByteArray
    sourceDigest(const QString& path, const echo::audio::OfflineRenderCallbacks& callbacks);
    // Cache hits and committed entries are complete. An optional private source
    // lets a single preview read the same PCM while its writer is still active.
    Result prepare(
        const QString& source,
        QVariantMap identity,
        const echo::audio::PlaybackAdjustment& adjustment,
        const echo::audio::OfflineRenderCallbacks& callbacks,
        quint64 maximumFrames = 0,
        echo::audio::PreparedPcmSource* preparingSource = nullptr,
        quint64 startupSourceFrame = 0
    ) const;
    // Pinned sources may still be read by a streaming preview, including later clips.
    void trim(
        quint64 maximumBytes = 4ULL * 1024ULL * 1024ULL * 1024ULL,
        const QSet<QString>& pinnedPaths = {}
    );

  private:
    QString root_;
    QString peer_root_;
};
