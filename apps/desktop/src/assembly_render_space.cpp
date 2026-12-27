#include "assembly_render_space.hpp"

#include <QCoreApplication>
#include <QLocale>
#include <QStorageInfo>
#include <algorithm>

AssemblySpaceError::AssemblySpaceError(const QString& volume, quint64 required, quint64 available) :
    std::runtime_error(
        QCoreApplication::translate(
            "AssemblyRenderSpace",
            "Not enough disk space on %1. This audio job needs %2, with %3 available."
        )
            .arg(
                volume,
                QLocale().formattedDataSize(static_cast<qint64>(required)),
                QLocale().formattedDataSize(static_cast<qint64>(available))
            )
            .toStdString()
    ) {}

void AssemblyRenderSpace::reserve(const QString& directory, quint64 bytes) {
    const std::lock_guard lock(mutex_);
    const QStorageInfo volume(directory);
    if (!volume.isValid() || !volume.isReady() || volume.bytesAvailable() < 0)
        return; // The atomic file writer still reports errors on unqueryable volumes.
    const auto key = volume.device().isEmpty() ? volume.rootPath().toUtf8() : volume.device();
    const auto available = static_cast<quint64>(volume.bytesAvailable());
    auto remaining = remaining_.find(key);
    if (remaining == remaining_.end())
        remaining = remaining_.insert(key, available);
    *remaining = std::min(*remaining, available);
    if (bytes > *remaining)
        throw AssemblySpaceError(volume.displayName(), bytes, *remaining);
    *remaining -= bytes;
}

void AssemblyRenderSpace::reserveDelivery(
    const QString& directory,
    const echo::audio::AssemblyMixPlan& mix,
    const echo::audio::AudioExportProfile& profile,
    std::size_t fileCount
) {
    // Compressed file sizes depend on the encoder and material. Check the
    // fixed PCM payload here and leave variable bitstreams to the writer.
    if (!profile.format.starts_with("wav_"))
        return;
    std::uint64_t end = 0;
    for (const auto& track : mix.tracks)
        for (const auto& clip : track.clips)
            end = std::max(
                end,
                clip.timeline_start_millis + (clip.source_end_millis - clip.source_start_millis)
            );
    if (mix.render_end_millis)
        end = std::min(end, mix.render_end_millis);
    if (end <= mix.render_start_millis)
        return;
    const auto frames = (end - mix.render_start_millis) * profile.sample_rate / 1000;
    const auto bytes = frames * profile.channels * (profile.bit_depth() / 8);
    reserve(directory, bytes * fileCount);
}
