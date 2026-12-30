#pragma once

#include "echo/audio/audio_export.hpp"
#include "echo/audio/offline_loudness_analyzer.hpp"

#include <QString>
#include <QVariantMap>

#include <optional>

class AssemblyRenderSpace;

enum class AssemblyStemMode { Tracks, MixOutputs, DeliveryPackage };

struct AssemblyStemDelivery {
    QString directory;
    int count = 0;
    std::optional<echo::audio::OfflineLoudnessResult> master_loudness;
};

// Use one prepared mix plan for every aligned file. Publish the folder only
// after all renders and the manifest are complete.
AssemblyStemDelivery exportAssemblyStems(
    const echo::audio::AssemblyMixPlan& mix,
    const QVariantMap& revision,
    const QString& parent,
    AssemblyStemMode mode,
    const echo::audio::AudioExportProfile& profile,
    AssemblyRenderSpace& space,
    const echo::audio::OfflineRenderCallbacks& callbacks,
    const QString& sourceDisclosure
);
