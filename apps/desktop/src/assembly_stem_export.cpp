#include "assembly_stem_export.hpp"
#include "qt_render_byte_sink.hpp"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QTemporaryDir>
#include <QUuid>

#include <algorithm>
#include <stdexcept>
#include <vector>

namespace {
struct Stem {
    QString name;
    std::size_t index;
    bool bus;
};

QString safeName(QString name) {
    name.replace(QRegularExpression(QStringLiteral(R"([/\\:\x00-\x1f])")), QStringLiteral("_"));
    name = name.simplified().left(48).trimmed();
    return name.isEmpty() || name.startsWith('.') ? QStringLiteral("Wave") : name;
}

std::vector<Stem> stemsFor(
    const echo::audio::AssemblyMixPlan& plan,
    const QVariantMap& revision,
    AssemblyStemMode mode
) {
    const auto tracks = revision.value("tracks").toList();
    const auto buses = revision.value("buses").toList();
    std::vector<Stem> stems;
    if (mode == AssemblyStemMode::MixOutputs) {
        for (std::size_t index = 0; index < plan.buses.size(); ++index)
            stems.push_back(
                {buses.at(static_cast<qsizetype>(index)).toMap().value("name").toString(),
                 index,
                 true}
            );
    }
    for (std::size_t index = 0; index < plan.tracks.size(); ++index) {
        if (mode == AssemblyStemMode::Tracks || !plan.tracks[index].output_bus_index)
            stems.push_back(
                {tracks.at(static_cast<qsizetype>(index)).toMap().value("name").toString(),
                 index,
                 false}
            );
    }
    return stems;
}

echo::audio::AssemblyMixPlan planFor(const echo::audio::AssemblyMixPlan& mix, const Stem& stem) {
    auto plan = mix;
    plan.master_gain_centibels = 0;
    plan.limiter_enabled = false;
    if (stem.bus) {
        plan.render_bus_index = stem.index;
        for (auto& track : plan.tracks) {
            std::erase_if(track.sends, [&](const auto& send) {
                return send.bus_index != stem.index;
            });
            if (track.output_bus_index != stem.index && track.sends.empty())
                track.muted = true;
        }
    } else {
        for (std::size_t index = 0; index < plan.tracks.size(); ++index) {
            auto& track = plan.tracks[index];
            track.muted = track.muted || index != stem.index;
            track.output_bus_index.reset();
            track.sends.clear();
        }
        plan.buses.clear();
    }
    return plan;
}
} // namespace

AssemblyStemDelivery exportAssemblyStems(
    const echo::audio::AssemblyMixPlan& mix,
    const QVariantMap& revision,
    const QString& parent,
    AssemblyStemMode mode,
    const echo::audio::AudioExportProfile& profile,
    const echo::audio::OfflineRenderCallbacks& callbacks,
    const QString& sourceDisclosure
) {
    QDir destination(parent);
    QTemporaryDir staging(destination.filePath(QStringLiteral(".wave-stems-XXXXXX")));
    if (!staging.isValid())
        throw std::runtime_error(staging.errorString().toStdString());

    const auto targets = stemsFor(mix, revision, mode);
    if (targets.empty())
        throw std::runtime_error("the arrangement has no stem outputs");
    const double count = static_cast<double>(targets.size());
    QJsonArray files;
    qint64 frameCount = 0;
    for (std::size_t index = 0; index < targets.size(); ++index) {
        if (callbacks.cancelled && callbacks.cancelled())
            throw echo::audio::OfflineRenderCancelled();
        const auto& target = targets[index];
        const QString name =
            QStringLiteral("%1 %2.%3")
                .arg(index + 1, 2, 10, QChar('0'))
                .arg(safeName(target.name), QString::fromStdString(profile.extension()));
        QFile output(staging.filePath(name));
        if (!output.open(QIODevice::WriteOnly | QIODevice::NewOnly))
            throw std::runtime_error(output.errorString().toStdString());
        QtRenderByteSink sink(output);
        const auto evidence = echo::audio::AudioExporter::render_assembly(
            planFor(mix, target),
            sink,
            profile,
            {.cancelled = callbacks.cancelled,
             .progress =
                 [&](double value) {
                     if (callbacks.progress)
                         callbacks.progress((static_cast<double>(index) + value) / count);
                 }},
            sourceDisclosure.toStdString()
        );
        if (!output.flush())
            throw std::runtime_error(output.errorString().toStdString());
        if (index == 0)
            frameCount = static_cast<qint64>(evidence.frame_count);
        else if (static_cast<qint64>(evidence.frame_count) != frameCount)
            throw std::runtime_error("stem frames are not aligned");
        files.append(
            QJsonObject{
                {"file", name},
                {"name", target.name},
                {"type", target.bus ? "bus" : "track"},
                {"integratedLufs", evidence.integrated_lufs},
                {"truePeakDbtp", evidence.true_peak_dbtp}
            }
        );
    }
    if (callbacks.cancelled && callbacks.cancelled())
        throw echo::audio::OfflineRenderCancelled();
    const QJsonObject manifest{
        {"schema", "wave.stems/1"},
        {"project", revision.value("name").toString()},
        {"revisionId", revision.value("revisionId").toLongLong()},
        {"mode", mode == AssemblyStemMode::Tracks ? "tracks" : "mix_outputs"},
        {"startMillis", static_cast<qint64>(mix.render_start_millis)},
        {"frames", frameCount},
        {"sampleRate", static_cast<int>(profile.sample_rate)},
        {"channels", static_cast<int>(profile.channels)},
        {"files", files}
    };
    QFile indexFile(staging.filePath(QStringLiteral("stems.json")));
    const QByteArray bytes = QJsonDocument(manifest).toJson(QJsonDocument::Indented);
    if (!indexFile.open(QIODevice::WriteOnly | QIODevice::NewOnly)
        || indexFile.write(bytes) != bytes.size() || !indexFile.flush())
        throw std::runtime_error(indexFile.errorString().toStdString());
    indexFile.close();

    const QString base = safeName(revision.value("name").toString()) + QStringLiteral(" - stems");
    const QString name =
        destination.exists(base)
            ? base + QStringLiteral(" - ") + QUuid::createUuid().toString(QUuid::Id128).left(8)
            : base;
    if (!destination.rename(QFileInfo(staging.path()).fileName(), name))
        throw std::runtime_error("could not publish the complete stems directory");
    return {destination.filePath(name), static_cast<int>(targets.size())};
}
