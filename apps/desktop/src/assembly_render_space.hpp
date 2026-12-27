#pragma once

#include "echo/audio/audio_export.hpp"

#include <QByteArray>
#include <QHash>
#include <QString>
#include <mutex>
#include <stdexcept>

class AssemblySpaceError final : public std::runtime_error {
  public:
    AssemblySpaceError(const QString& volume, quint64 required, quint64 available);
};

// One budget per render job. Parallel writers on the same volume share their
// remaining capacity even when the OS has yet to see the allocated bytes.
class AssemblyRenderSpace {
  public:
    void reserve(const QString& directory, quint64 bytes);
    void reserveDelivery(
        const QString& directory,
        const echo::audio::AssemblyMixPlan& mix,
        const echo::audio::AudioExportProfile& profile,
        std::size_t fileCount = 1
    );

  private:
    std::mutex mutex_;
    QHash<QByteArray, quint64> remaining_;
};
