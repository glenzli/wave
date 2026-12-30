//! Shared ownership of immutable peak buffers between the loader and the timeline.
#pragma once

#include <QMetaType>
#include <memory>

namespace echo::desktop {
struct WaveformArtifactWire;
}

using SourceWaveformData = std::shared_ptr<const echo::desktop::WaveformArtifactWire>;
Q_DECLARE_METATYPE(SourceWaveformData)
