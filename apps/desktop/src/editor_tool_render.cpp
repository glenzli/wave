//! Real native prepare/DSP/encode into a private sibling candidate. Rust owns
//! validation, no-clobber publication, provenance and durable retry receipts.
#include "editor_tool_render.hpp"
#include "audio_export_options.hpp"
#include "desktop_backend.hpp"
#include "echo/audio/audio_export.hpp"
#include "playback_adjustment_projection.hpp"
#include "qt_render_byte_sink.hpp"
#include <QDir>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QStringList>
#include <QTemporaryFile>
#include <QVariant>
#include <stdexcept>

QJsonObject renderEditorToolJob(DesktopBackend& backend, const QJsonObject& job) {
    try {
        QElapsedTimer elapsed;
        elapsed.start();
        const auto base = job.value("base").toObject();
        const auto id = base.value("asset_id").toString();
        QVariantMap asset;
        for (const auto& value : backend.listAssets()) {
            const auto map = value.toMap();
            if (map.value("id").toString() == id) {
                asset = map;
                break;
            }
        }
        if (asset.isEmpty()
            || asset.value("adjustmentRevision").toLongLong()
                   != base.value("adjustment_revision").toInteger())
            throw std::runtime_error("saved adjustment projection changed");
        asset.insert("gainCentibels", job.value("gain_centibels").toInt());
        if (job.value("controls").isObject()) {
            const auto controls = job.value("controls").toObject();
            asset.insert("trimStartMillis", controls.value("trim_start_millis").toInteger());
            asset.insert("trimEndMillis", controls.value("trim_end_millis").toInteger());
            asset.insert("fadeInMillis", controls.value("fade_in_millis").toInteger());
            asset.insert("fadeOutMillis", controls.value("fade_out_millis").toInteger());
            // New jobs carry the complete proposed timeline, including preview
            // changes that have not been saved. Legacy jobs retain saved regions
            // unless they explicitly request the historical identity projection.
            if (controls.contains("segments")) {
                if (!controls.value("segments").isArray())
                    throw std::runtime_error("source segments must be an array");
                const auto segments = controls.value("segments").toArray();
                if (segments.isEmpty() || segments.size() > 128)
                    throw std::runtime_error("source timeline must contain 1 to 128 segments");
                const QStringList states{"audible", "muted", "hidden"};
                const QStringList curves{"linear", "smooth", "equal_power"};
                QVariantList values;
                for (const auto& value : segments) {
                    const auto segment = value.toObject();
                    const auto state = states.indexOf(segment.value("state").toString());
                    const auto fade_in = curves.indexOf(segment.value("fade_in_curve").toString());
                    const auto fade_out =
                        curves.indexOf(segment.value("fade_out_curve").toString());
                    if (state < 0 || fade_in < 0 || fade_out < 0)
                        throw std::runtime_error("unknown source segment state or fade curve");
                    values.append(
                        QVariantMap{
                            {"sourceStartMillis",
                             segment.value("source_start_millis").toInteger(-1)},
                            {"sourceEndMillis", segment.value("source_end_millis").toInteger(-1)},
                            {"state", static_cast<int>(state)},
                            {"gainCentibels", segment.value("gain_centibels").toInt()},
                            {"fadeInMillis", segment.value("fade_in_millis").toInteger(-1)},
                            {"fadeOutMillis", segment.value("fade_out_millis").toInteger(-1)},
                            {"fadeInCurve", static_cast<int>(fade_in)},
                            {"fadeOutCurve", static_cast<int>(fade_out)},
                            {"gapAfterMillis", segment.value("gap_after_millis").toInteger(-1)},
                        }
                    );
                }
                asset.insert("editSegments", values);
            } else if (controls.value("identity_timeline").toBool()) {
                asset.insert("editSegments", QVariantList{});
            }
        }
        auto adjustment = PlaybackAdjustmentProjection::fromAssetMap(asset);
        if (!adjustment)
            throw std::runtime_error("native adjustment projection unavailable");
        const auto controls = job.value("controls").toObject();
        if (controls.contains("low_cut_hertz"))
            adjustment->low_cut_hertz =
                static_cast<std::uint16_t>(controls.value("low_cut_hertz").toInt());
        if (controls.value("equalizer").isObject()) {
            const auto equalizer = controls.value("equalizer").toObject();
            const auto bands = equalizer.value("bands").toArray();
            if (bands.size() != static_cast<qsizetype>(echo::audio::kParametricEqualizerBandCount))
                throw std::runtime_error("equalizer must contain exactly six bands");
            adjustment->equalizer.enabled = equalizer.value("enabled").toBool();
            const QStringList kinds{"bell", "low_shelf", "high_shelf", "notch"};
            for (qsizetype index = 0; index < bands.size(); ++index) {
                const auto band = bands[index].toObject();
                const auto kind = kinds.indexOf(band.value("filter_kind").toString());
                if (kind < 0)
                    throw std::runtime_error("unknown equalizer filter kind");
                adjustment->equalizer.bands[static_cast<std::size_t>(index)] = {
                    band.value("enabled").toBool(),
                    static_cast<echo::audio::EqualizerFilterKind>(kind),
                    static_cast<std::uint16_t>(band.value("frequency_hertz").toInt()),
                    static_cast<std::uint16_t>(band.value("q_hundredths").toInt()),
                    static_cast<std::int16_t>(band.value("gain_centibels").toInt()),
                };
            }
        }
        QVariantMap options;
        if (job.value("profile").isObject()) {
            const auto value = job.value("profile").toObject();
            options.insert("format", value.value("format").toString());
            options.insert("sampleRate", value.value("sample_rate").toInteger(48000));
            options.insert("channels", value.value("channels").toInteger(2));
            options.insert("bitrateKbps", value.value("bitrate_kbps").toInteger(192));
        }
        const auto profile = AudioExportOptions::profile(options);
        const auto directory = QFileInfo(job.value("destination").toString()).absolutePath();
        QTemporaryFile candidate(QDir(directory).filePath(QStringLiteral(".echo-tool-XXXXXX")));
        if (!candidate.open())
            throw std::runtime_error(candidate.errorString().toStdString());
        QtRenderByteSink sink(candidate);
        echo::audio::OfflineRenderCallbacks callbacks;
        const auto timeout = job.value("timeout_ms").toInt();
        callbacks.cancelled = [&] { return elapsed.elapsed() >= timeout; };
        const auto comment = job.value("source_disclosure_comment").toString();
        const auto result = echo::audio::AudioExporter::render(
            job.value("source_path").toString().toStdString(),
            *adjustment,
            sink,
            profile,
            callbacks,
            comment.toStdString()
        );
        if (!candidate.flush())
            throw std::runtime_error(candidate.errorString().toStdString());
        candidate.close();
        if (callbacks.cancelled())
            throw echo::audio::OfflineRenderCancelled();
        QJsonObject evidence{
            {"sample_rate", static_cast<qint64>(result.sample_rate)},
            {"channel_count", static_cast<qint64>(result.channel_count)},
            {"bit_depth", result.bit_depth},
            {"frame_count", static_cast<qint64>(result.frame_count)},
            {"size_bytes", static_cast<qint64>(result.size_bytes)},
            {"integrated_lufs", result.integrated_lufs},
            {"true_peak_dbtp", result.true_peak_dbtp},
            {"source_disclosure_comment", comment}
        };
        // If the process fails during the Catalog/publication handoff, the
        // prepared receipt must still have its candidate as recovery evidence.
        candidate.setAutoRemove(false);
        const auto response =
            QJsonDocument::fromJson(
                backend.editorToolFinish(
                    QJsonDocument(job).toJson(QJsonDocument::Compact),
                    candidate.fileName(),
                    QJsonDocument(evidence).toJson(QJsonDocument::Compact),
                    static_cast<quint32>(std::max<qint64>(0, timeout - elapsed.elapsed()))
                )
            )
                .object();
        candidate.setAutoRemove(!response.value("retain_candidate").toBool());
        return response;
    } catch (const echo::audio::OfflineRenderCancelled&) {
        return {
            {"schema_version", 1},
            {"ok", false},
            {"error",
             QJsonObject{
                 {"code", "render_cancelled"},
                 {"message", "render deadline elapsed; no file published"}
             }}
        };
    } catch (const std::exception& error) {
        return {
            {"schema_version", 1},
            {"ok", false},
            {"error",
             QJsonObject{
                 {"code",
                  std::string(error.what()).find("[encoder_unavailable]") != std::string::npos
                      ? "encoder_unavailable"
                      : "render_failed"},
                 {"message", QString::fromUtf8(error.what())}
             }}
        };
    }
}
