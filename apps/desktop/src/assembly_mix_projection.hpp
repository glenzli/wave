#pragma once

#include "echo/audio/assembly.hpp"
#include <QVariantMap>

/// Resolve the saved Wave bus identities and authored inserts to mixer indices.
bool projectAssemblyRouting(const QVariantMap& revision, echo::audio::AssemblyMixPlan& plan);

std::optional<echo::audio::AssemblyDynamicsSettings>
projectAssemblyDynamicsInsert(const QVariantMap& node, std::optional<std::size_t> keyTrack = {});

bool projectAssemblyVolumeAutomation(
    const QVariantMap& value,
    echo::audio::AssemblyVolumeAutomation& result
);
