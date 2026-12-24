#pragma once

#include "echo/audio/assembly.hpp"
#include <QVariantMap>

/// Resolve the saved Wave bus identities and authored inserts to mixer indices.
bool projectAssemblyRouting(const QVariantMap& revision, echo::audio::AssemblyMixPlan& plan);
