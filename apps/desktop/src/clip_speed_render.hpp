//! Pitch-preserving rendering of an interval in a pinned source's linear time.
#pragma once

#include "echo/audio/adjustment.hpp"
#include <QByteArray>
#include <QString>
#include <stop_token>

QByteArray renderClipSpeed(
    const QString& source,
    const echo::audio::PlaybackAdjustment& adjustment,
    qint64 sourceStartMillis,
    qint64 sourceEndMillis,
    int percent,
    const QString& destination,
    std::stop_token stop
);
