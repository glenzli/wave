#include "assembly_mix_projection.hpp"

#include <QHash>

#include <cmath>

using namespace echo::audio;

namespace {

template <typename T> T number(const QVariantMap& value, const char* key) {
    return static_cast<T>(value.value(QLatin1String(key)).toInt());
}

bool project_inserts(const QVariantMap& strip, std::vector<AssemblyInsert>& results) {
    const auto inserts = strip.value(QStringLiteral("inserts")).toList();
    if (static_cast<std::size_t>(inserts.size()) > kMaximumAssemblyInserts)
        return false;
    for (const auto& item : inserts) {
        const auto node = item.toMap();
        const auto kind = node.value(QStringLiteral("kind")).toString();
        const auto enabled = node.value(QStringLiteral("enabled")).toBool();
        if (kind == QStringLiteral("high_pass")) {
            results.push_back(
                {enabled, AssemblyHighPass{number<std::uint16_t>(node, "cutoffHertz")}}
            );
        } else if (kind == QStringLiteral("equalizer")) {
            ParametricEqualizerAdjustment eq;
            eq.bands[0].gain_centibels = number<std::int16_t>(node, "lowCentibels");
            eq.bands[2].gain_centibels = number<std::int16_t>(node, "midCentibels");
            eq.bands[2].frequency_hertz = number<std::uint16_t>(node, "midHertz");
            eq.bands[5].gain_centibels = number<std::int16_t>(node, "highCentibels");
            results.push_back({enabled, eq});
        } else if (kind == QStringLiteral("compressor")) {
            results.push_back(
                {enabled,
                 CompressorAdjustment{
                     .enabled = true,
                     .threshold_centibels = number<std::int16_t>(node, "thresholdCentibels"),
                     .ratio_tenths = number<std::uint16_t>(node, "ratioTenths"),
                     .attack_millis = number<std::uint16_t>(node, "attackMillis"),
                     .release_millis = number<std::uint16_t>(node, "releaseMillis"),
                     .makeup_centibels = number<std::int16_t>(node, "makeupCentibels"),
                 }}
            );
        } else if (kind == QStringLiteral("reverb")) {
            results.push_back(
                {enabled,
                 ReverbAdjustment{
                     .enabled = true,
                     .mix_percent = number<std::uint8_t>(node, "mixPercent"),
                     .pre_delay_millis = number<std::uint16_t>(node, "preDelayMillis"),
                     .decay_millis = number<std::uint16_t>(node, "decayMillis"),
                 }}
            );
        } else if (kind == QStringLiteral("delay")) {
            results.push_back(
                {enabled,
                 EchoAdjustment{
                     .delay_millis = number<std::uint16_t>(node, "delayMillis"),
                     .feedback_percent = number<std::uint8_t>(node, "feedbackPercent"),
                     .mix_percent = number<std::uint8_t>(node, "mixPercent"),
                 }}
            );
        } else {
            return false;
        }
    }
    return true;
}

} // namespace

bool projectAssemblyVolumeAutomation(const QVariantMap& value, AssemblyVolumeAutomation& result) {
    const auto points = value.value(QStringLiteral("points")).toList();
    if (static_cast<std::size_t>(points.size()) > kMaximumVolumeAutomationPoints)
        return false;
    result.enabled = value.value(QStringLiteral("enabled")).toBool();
    result.points.reserve(static_cast<std::size_t>(points.size()));
    for (const auto& item : points) {
        const auto point = item.toMap();
        bool time_ok = false;
        bool gain_ok = false;
        const double time = point.value(QStringLiteral("timelineMillis")).toDouble(&time_ok);
        const double gain = point.value(QStringLiteral("gainCentibels")).toDouble(&gain_ok);
        if (!time_ok || !gain_ok || !(time >= 0 && time <= kMaximumAssemblyDurationMillis)
            || !(
                gain >= kMinimumVolumeAutomationCentibels
                && gain <= kMaximumVolumeAutomationCentibels
            )
            || std::trunc(time) != time || std::trunc(gain) != gain
            || (!result.points.empty() && time <= result.points.back().timeline_millis))
            return false;
        result.points.push_back(
            {static_cast<std::uint64_t>(time), static_cast<std::int16_t>(gain)}
        );
    }
    return true;
}

bool projectAssemblyRouting(const QVariantMap& revision, AssemblyMixPlan& plan) {
    const auto buses = revision.value(QStringLiteral("buses")).toList();
    const auto tracks = revision.value(QStringLiteral("tracks")).toList();
    if (static_cast<std::size_t>(buses.size()) > kMaximumAssemblyBuses
        || static_cast<std::size_t>(tracks.size()) != plan.tracks.size())
        return false;
    QHash<QString, std::size_t> bus_indices;
    for (const auto& item : buses) {
        const auto value = item.toMap();
        const auto id = value.value(QStringLiteral("id")).toString();
        if (id.isEmpty() || bus_indices.contains(id))
            return false;
        bus_indices.insert(id, plan.buses.size());
        AssemblyBusMix bus;
        bus.gain_centibels = number<std::int16_t>(value, "gainCentibels");
        bus.pan_percent = number<std::int16_t>(value, "panPercent");
        bus.muted = value.value(QStringLiteral("muted")).toBool();
        if (!project_inserts(value, bus.inserts)
            || !projectAssemblyVolumeAutomation(
                value.value(QStringLiteral("volumeAutomation")).toMap(),
                bus.volume_automation
            ))
            return false;
        plan.buses.push_back(std::move(bus));
    }
    for (qsizetype i = 0; i < tracks.size(); ++i) {
        const auto value = tracks[i].toMap();
        auto& track = plan.tracks[static_cast<std::size_t>(i)];
        if (!project_inserts(value, track.inserts)
            || !projectAssemblyVolumeAutomation(
                value.value(QStringLiteral("volumeAutomation")).toMap(),
                track.volume_automation
            ))
            return false;
        const auto output = value.value(QStringLiteral("outputBusId")).toString();
        if (!output.isEmpty()) {
            const auto found = bus_indices.constFind(output);
            if (found == bus_indices.cend())
                return false;
            track.output_bus_index = found.value();
        }
        for (const auto& item : value.value(QStringLiteral("sends")).toList()) {
            const auto send = item.toMap();
            const auto found =
                bus_indices.constFind(send.value(QStringLiteral("busId")).toString());
            if (found == bus_indices.cend())
                return false;
            track.sends.push_back({found.value(), number<std::int16_t>(send, "gainCentibels")});
        }
    }
    return true;
}
