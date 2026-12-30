#include "assembly_stem_export.hpp"
#include "assembly_render_space.hpp"
#include "qt_render_byte_sink.hpp"

#include <QDebug>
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
#include <atomic>
#include <chrono>
#include <exception>
#include <mutex>
#include <stdexcept>
#include <thread>
#include <vector>

namespace {
enum class OutputKind { Master, Bus, DirectTrack, Track };

struct Stem {
    QString name;
    std::size_t index;
    OutputKind kind;
};

struct StemFile {
    QString name;
    echo::audio::OfflineRenderResult audio;
};

const char* outputType(OutputKind kind) {
    switch (kind) {
    case OutputKind::Master:
        return "master";
    case OutputKind::Bus:
        return "bus";
    case OutputKind::DirectTrack:
        return "direct_track";
    case OutputKind::Track:
        return "track";
    }
    Q_UNREACHABLE();
}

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
    const bool package = mode == AssemblyStemMode::DeliveryPackage;
    if (package)
        stems.push_back({QStringLiteral("Master"), 0, OutputKind::Master});
    if (mode != AssemblyStemMode::Tracks) {
        for (std::size_t index = 0; index < plan.buses.size(); ++index)
            stems.push_back(
                {buses.at(static_cast<qsizetype>(index)).toMap().value("name").toString(),
                 index,
                 OutputKind::Bus}
            );
        for (std::size_t index = 0; index < plan.tracks.size(); ++index) {
            if (!plan.tracks[index].output_bus_index)
                stems.push_back(
                    {tracks.at(static_cast<qsizetype>(index)).toMap().value("name").toString(),
                     index,
                     package ? OutputKind::DirectTrack : OutputKind::Track}
                );
        }
    }
    if (mode != AssemblyStemMode::MixOutputs) {
        for (std::size_t index = 0; index < plan.tracks.size(); ++index)
            stems.push_back(
                {tracks.at(static_cast<qsizetype>(index)).toMap().value("name").toString(),
                 index,
                 OutputKind::Track}
            );
    }
    return stems;
}

echo::audio::AssemblyMixPlan planFor(const echo::audio::AssemblyMixPlan& mix, const Stem& stem) {
    auto plan = mix;
    if (stem.kind == OutputKind::Master)
        return plan;
    plan.master_gain_centibels = 0;
    plan.limiter_enabled = false;
    if (stem.kind == OutputKind::Bus) {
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
    AssemblyRenderSpace& space,
    const echo::audio::OfflineRenderCallbacks& callbacks,
    const QString& sourceDisclosure
) {
    const auto targets = stemsFor(mix, revision, mode);
    if (targets.empty())
        throw std::runtime_error("the arrangement has no stem outputs");
    space.reserveDelivery(parent, mix, profile, targets.size());
    const bool package = mode == AssemblyStemMode::DeliveryPackage;
    QDir destination(parent);
    QTemporaryDir staging(destination.filePath(QStringLiteral(".wave-stems-XXXXXX")));
    if (!staging.isValid())
        throw std::runtime_error(staging.errorString().toStdString());
    const auto staging_path = staging.path();
    const auto extension = QString::fromStdString(profile.extension());
    const auto disclosure = sourceDisclosure.toStdString();
    const bool trace = qEnvironmentVariableIsSet("WAVE_DEBUG_DELIVERY_TIMING");
    const double count = static_cast<double>(targets.size());
    std::vector<StemFile> rendered(targets.size());
    std::atomic<std::size_t> next{0};
    std::atomic<bool> failed{false};
    std::exception_ptr failure;
    std::mutex progress_mutex;
    double total_progress = 0;
    const auto cancelled = [&] {
        return failed.load(std::memory_order_relaxed)
               || (callbacks.cancelled && callbacks.cancelled());
    };
    const auto render = [&](std::size_t index) {
        const auto started =
            trace ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{};
        const auto& target = targets[index];
        const QString name = QStringLiteral("%1 %2.%3")
                                 .arg(index + 1, 2, 10, QChar('0'))
                                 .arg(safeName(target.name), extension);
        QFile output(QDir(staging_path).filePath(name));
        if (!output.open(QIODevice::WriteOnly | QIODevice::NewOnly))
            throw std::runtime_error(output.errorString().toStdString());
        double file_progress = 0;
        const auto report = [&](double value) {
            if (!callbacks.progress)
                return;
            const std::lock_guard lock(progress_mutex);
            total_progress += value - file_progress;
            file_progress = value;
            callbacks.progress(std::min(1.0, total_progress / count));
        };
        QtRenderByteSink sink(output);
        const auto audio = echo::audio::AudioExporter::render_assembly(
            planFor(mix, target),
            sink,
            profile,
            {.cancelled = cancelled,
             .progress = [&](double value) { report(std::min(0.99, value)); }},
            disclosure
        );
        if (!output.flush())
            throw std::runtime_error(output.errorString().toStdString());
        output.close();
        rendered[index] = {name, audio};
        report(1.0);
        if (trace)
            qInfo() << "Wave delivery stem" << index + 1 << "wall ms"
                    << std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - started
                       )
                           .count();
    };
    const auto render_available = [&] {
        try {
            while (!cancelled()) {
                const auto index = next.fetch_add(1, std::memory_order_relaxed);
                if (index >= targets.size())
                    return;
                render(index);
            }
        } catch (...) {
            // The first worker to fail owns the error. The publisher reads
            // it after both workers have stopped using the staging directory.
            if (!failed.exchange(true, std::memory_order_relaxed))
                failure = std::current_exception();
        }
    };
    // Bound concurrent encoders and disk writers so transport can keep playing.
    std::jthread additional_renderer;
    if (targets.size() > 1 && std::thread::hardware_concurrency() >= 4)
        additional_renderer = std::jthread(render_available);
    render_available();
    if (additional_renderer.joinable())
        additional_renderer.join();
    if (failure)
        std::rethrow_exception(failure);
    if (cancelled())
        throw echo::audio::OfflineRenderCancelled();

    QJsonArray files;
    const auto frameCount = static_cast<qint64>(rendered.front().audio.frame_count);
    for (std::size_t index = 0; index < targets.size(); ++index) {
        const auto& file = rendered[index];
        const auto& target = targets[index];
        if (static_cast<qint64>(file.audio.frame_count) != frameCount)
            throw std::runtime_error("stem frames are not aligned");
        files.append(
            QJsonObject{
                {"file", file.name},
                {"name", target.name},
                {"type", QString::fromLatin1(outputType(target.kind))},
                {"integratedLufs", file.audio.integrated_lufs},
                {"truePeakDbtp", file.audio.true_peak_dbtp}
            }
        );
    }
    if (callbacks.cancelled && callbacks.cancelled())
        throw echo::audio::OfflineRenderCancelled();
    QJsonObject manifest{
        {"schema", package ? "wave.delivery/1" : "wave.stems/1"},
        {"project", revision.value("name").toString()},
        {"revisionId", revision.value("revisionId").toLongLong()},
        {"mode",
         package                            ? "delivery_package"
         : mode == AssemblyStemMode::Tracks ? "tracks"
                                            : "mix_outputs"},
        {"startMillis", static_cast<qint64>(mix.render_start_millis)},
        {"frames", frameCount},
        {"sampleRate", static_cast<int>(profile.sample_rate)},
        {"channels", static_cast<int>(profile.channels)},
        {"files", files}
    };
    if (package) {
        manifest.insert(QStringLiteral("projectId"), revision.value("id").toString());
        manifest.insert(QStringLiteral("format"), QString::fromStdString(profile.format));
        manifest.insert(QStringLiteral("bitDepth"), profile.bit_depth());
    }
    QFile indexFile(
        staging.filePath(package ? QStringLiteral("delivery.json") : QStringLiteral("stems.json"))
    );
    const QByteArray bytes = QJsonDocument(manifest).toJson(QJsonDocument::Indented);
    if (!indexFile.open(QIODevice::WriteOnly | QIODevice::NewOnly)
        || indexFile.write(bytes) != bytes.size() || !indexFile.flush())
        throw std::runtime_error(indexFile.errorString().toStdString());
    indexFile.close();

    if (callbacks.cancelled && callbacks.cancelled())
        throw echo::audio::OfflineRenderCancelled();
    const QString base = safeName(revision.value("name").toString())
                         + (package ? QStringLiteral(" - delivery") : QStringLiteral(" - stems"));
    const QString name =
        destination.exists(base)
            ? base + QStringLiteral(" - ") + QUuid::createUuid().toString(QUuid::Id128).left(8)
            : base;
    if (!destination.rename(QFileInfo(staging.path()).fileName(), name))
        throw std::runtime_error("could not publish the complete stems directory");
    AssemblyStemDelivery delivery{
        .directory = destination.filePath(name),
        .count = static_cast<int>(targets.size()),
        .master_loudness = std::nullopt
    };
    if (package) {
        const auto& master = rendered.front().audio;
        delivery.master_loudness = {master.integrated_lufs, master.true_peak_dbtp};
    }
    return delivery;
}
