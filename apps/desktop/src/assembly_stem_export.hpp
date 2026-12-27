#pragma once

#include "echo/audio/audio_export.hpp"

#include <QString>
#include <QVariantMap>

enum class AssemblyStemMode { Tracks, MixOutputs };

struct AssemblyStemDelivery {
    QString directory;
    int count = 0;
};

// Use one prepared mix plan for every aligned file. Publish the folder only
// after all renders and the manifest are complete.
AssemblyStemDelivery exportAssemblyStems(
    const echo::audio::AssemblyMixPlan& mix,
    const QVariantMap& revision,
    const QString& parent,
    AssemblyStemMode mode,
    const echo::audio::AudioExportProfile& profile,
    const echo::audio::OfflineRenderCallbacks& callbacks,
    const QString& sourceDisclosure
);
