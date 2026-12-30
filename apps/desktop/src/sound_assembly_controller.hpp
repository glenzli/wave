//! Background preparation, preview, and atomic mixdown for Sound Assembly.

#pragma once

#include <QObject>
#include <QTemporaryDir>
#include <QUrl>
#include <QVariantMap>

#include "assembly_impact_cache.hpp"
#include "assembly_stem_export.hpp"
#include "echo/audio/assembly.hpp"
#include <atomic>
#include <cstdint>
#include <memory>
#include <optional>
#include <thread>

class DesktopBackend;
class PlaybackController;
class AssemblyAuditionLoudness;

class SoundAssemblyController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantMap exportOptions MEMBER export_options_)
    Q_PROPERTY(int reusedSourceCount READ reusedSourceCount NOTIFY stateChanged)
    Q_PROPERTY(bool running READ running NOTIFY stateChanged)
    Q_PROPERTY(bool exporting READ exporting NOTIFY stateChanged)
    Q_PROPERTY(bool cancellingExport READ cancellingExport NOTIFY stateChanged)
    Q_PROPERTY(bool exportCancelled READ exportCancelled NOTIFY stateChanged)
    Q_PROPERTY(bool preparingPlayback READ preparingPlayback NOTIFY stateChanged)
    Q_PROPERTY(bool hasPreview READ hasPreview NOTIFY stateChanged)
    Q_PROPERTY(bool hasResult READ hasResult NOTIFY stateChanged)
    Q_PROPERTY(bool hasMixLoudness READ hasMixLoudness NOTIFY stateChanged)
    Q_PROPERTY(qreal progress READ progress NOTIFY progressChanged)
    Q_PROPERTY(QString outputPath READ outputPath NOTIFY stateChanged)
    Q_PROPERTY(int stemCount READ stemCount NOTIFY stateChanged)
    Q_PROPERTY(qreal integratedLufs READ integratedLufs NOTIFY stateChanged)
    Q_PROPERTY(qreal truePeakDbtp READ truePeakDbtp NOTIFY stateChanged)
    Q_PROPERTY(bool canMatchAuditionLoudness READ canMatchAuditionLoudness NOTIFY stateChanged)
    Q_PROPERTY(QVariantMap auditionLoudness READ auditionLoudness NOTIFY auditionLoudnessChanged)
    Q_PROPERTY(QString errorText READ errorText NOTIFY stateChanged)
    Q_PROPERTY(int trackLimit READ trackLimit CONSTANT)
    Q_PROPERTY(int clipLimit READ clipLimit CONSTANT)
    Q_PROPERTY(int busLimit READ busLimit CONSTANT)
    Q_PROPERTY(int insertLimit READ insertLimit CONSTANT)
    Q_PROPERTY(int volumeAutomationPointLimit READ volumeAutomationPointLimit CONSTANT)

  public:
    explicit SoundAssemblyController(
        DesktopBackend& backend,
        PlaybackController& player,
        QObject* parent = nullptr
    );
    ~SoundAssemblyController() override;
    void sharePreparedSourcesWith(SoundAssemblyController& peer);

    Q_INVOKABLE void preparePreview(const QVariantMap& revision);
    Q_INVOKABLE void prepareRangePreview(
        const QVariantMap& revision,
        qint64 startMillis,
        qint64 endMillis,
        qint64 firstPlayMillis = -1
    );
    Q_INVOKABLE void prepareHandoffPreview(
        const QVariantMap& revision,
        const QVariantMap& alternate,
        qint64 startMillis,
        qint64 endMillis,
        qint64 alternateEndMillis,
        qint64 firstPlayMillis,
        const QVariantList& editedRanges = {},
        bool keepWindowHistory = false
    );
    Q_INVOKABLE void measureHandoffImpact(
        const QVariantMap& revision,
        const QVariantMap& alternate,
        const QVariantList& editedRanges,
        qint64 auditionEndMillis,
        bool portable = false,
        const QVariantMap& saved = {}
    );
    Q_INVOKABLE QVariantMap cachedHandoffImpact(
        const QVariantMap& revision,
        const QVariantMap& alternate,
        const QVariantList& editedRanges,
        qint64 auditionEndMillis
    );
    Q_INVOKABLE bool handoffImpactIsCurrent(const QString& receipt) const;
    Q_INVOKABLE void clearHandoffImpactCache();
    Q_INVOKABLE quint64 startedHandoffImpactScans() const {
        return impact_scans_.load(std::memory_order_relaxed);
    }
    Q_INVOKABLE void exportAssembly(
        const QVariantMap& revision,
        const QUrl& destination,
        qint64 startMillis = 0,
        qint64 endMillis = 0
    );
    Q_INVOKABLE void renderReference(
        const QVariantMap& revision,
        const QUrl& destination,
        qint64 startMillis,
        qint64 endMillis
    );
    Q_INVOKABLE void exportStems(
        const QVariantMap& revision,
        const QUrl& directory,
        bool mixOutputs,
        qint64 startMillis = 0,
        qint64 endMillis = 0
    );
    Q_INVOKABLE void exportDeliveryPackage(
        const QVariantMap& revision,
        const QUrl& directory,
        qint64 startMillis = 0,
        qint64 endMillis = 0
    );
    Q_INVOKABLE void saveToMemory(const QVariantMap& revision);
    Q_INVOKABLE void cancel();
    Q_INVOKABLE void cancelExport();
    Q_INVOKABLE bool playPreview(qint64 startMillis = 0);
    Q_INVOKABLE bool switchHandoffPreview(bool alternate);
    Q_INVOKABLE void closeHandoffPreview();
    Q_INVOKABLE void matchAuditionLoudness();
    Q_INVOKABLE void clearAuditionLoudness();
    bool canMatchAuditionLoudness() const;
    QVariantMap auditionLoudness() const;
    Q_INVOKABLE bool updatePreviewMix(const QVariantMap& revision, bool updatePlayback);
    Q_INVOKABLE bool previewFaderGain(const QString& stripId, bool bus, int centibels);
    Q_INVOKABLE bool editPreviewDynamics(
        const QString& stripId,
        bool bus,
        int slot,
        const QVariantMap& node,
        bool alternate,
        bool commit,
        bool updatePlayback
    );

    int reusedSourceCount() const {
        return reused_source_count_;
    }
    int trackLimit() const {
        return static_cast<int>(echo::audio::kMaximumAssemblyTracks);
    }
    int clipLimit() const {
        return static_cast<int>(echo::audio::kMaximumAssemblyClips);
    }
    int busLimit() const {
        return static_cast<int>(echo::audio::kMaximumAssemblyBuses);
    }
    int insertLimit() const {
        return static_cast<int>(echo::audio::kMaximumAssemblyInserts);
    }
    int volumeAutomationPointLimit() const {
        return static_cast<int>(echo::audio::kMaximumVolumeAutomationPoints);
    }
    [[nodiscard]] bool running() const;
    bool exporting() const {
        return running_ && delivering_;
    }
    bool cancellingExport() const {
        return exporting() && cancel_requested_;
    }
    bool exportCancelled() const {
        return export_cancelled_;
    }
    bool preparingPlayback() const {
        return static_cast<bool>(preview_preparation_);
    }
    [[nodiscard]] bool hasPreview() const;
    [[nodiscard]] bool hasResult() const;
    [[nodiscard]] bool hasMixLoudness() const {
        return has_result_ && mix_loudness_.has_value();
    }
    [[nodiscard]] qreal progress() const;
    [[nodiscard]] QString outputPath() const;
    int stemCount() const {
        return stem_count_;
    }
    [[nodiscard]] qreal integratedLufs() const;
    [[nodiscard]] qreal truePeakDbtp() const;
    [[nodiscard]] QString errorText() const;

  signals:
    void stateChanged();
    void progressChanged();
    void auditionLoudnessChanged();
    void previewImpactMeasured(const QVariantMap& impact);
    void memorySaved(const QString& assemblyId);

  private:
    struct PortableImpact {
        QVariantMap candidate;
        QVariantMap saved;
    };
    struct AlternatePreview {
        QVariantMap revision;
        qint64 end_millis;
        QVariantList edited_ranges;
        bool keep_window_history = false;
        std::optional<std::uint64_t> audition_end_frame;
        std::optional<AssemblyImpactCache::Input> impact_input = std::nullopt;
        std::optional<PortableImpact> portable_impact = std::nullopt;
    };
    QVariantMap export_options_;
    void exportFolder(
        const QVariantMap& revision,
        const QUrl& directory,
        AssemblyStemMode mode,
        qint64 startMillis,
        qint64 endMillis
    );
    void start(
        const QVariantMap& revision,
        const QString& destination,
        bool preview,
        bool preserveMemory = false,
        qint64 startMillis = 0,
        qint64 endMillis = 0,
        std::optional<AssemblyStemMode> stems = std::nullopt,
        qint64 firstPlayMillis = -1,
        bool privateReference = false,
        std::optional<AlternatePreview> alternate = std::nullopt
    );
    void discardPreparingPlayback();
    void stopWorker();
    void reject(const QString& message);

    DesktopBackend& backend_;
    PlaybackController& player_;
    QTemporaryDir preview_directory_;
    QString peer_source_cache_;
    std::jthread worker_;
    std::atomic<std::uint64_t> generation_{0};
    std::atomic<quint64> impact_scans_{0};
    AssemblyImpactCache impact_cache_;
    int reused_source_count_ = 0;
    bool running_ = false;
    bool delivering_ = false;
    bool cancel_requested_ = false;
    bool export_cancelled_ = false;
    bool has_result_ = false;
    int stem_count_ = 0;
    qreal progress_ = 0.0;
    // The job clears the flag when PCM is ready. The UI keeps its handle until publication.
    std::shared_ptr<std::atomic_bool> preview_preparation_;
    std::optional<echo::audio::AssemblyMixPlan> preview_plan_;
    std::optional<echo::audio::AssemblyMixPlan> alternate_preview_plan_;
    QVariantMap preview_revision_;
    QString output_path_;
    std::optional<echo::audio::OfflineLoudnessResult> mix_loudness_;
    QString error_text_;
    std::unique_ptr<AssemblyAuditionLoudness> audition_loudness_;
};
