//! Playback controller over Qt 6.11's callback-based QAudioSink API.
//!
//! One sink is created for the controller lifetime and reused across plays:
//! disposing a CoreAudio audio unit on replay crashes Qt 6.11.1's CoreAudio
//! backend, so pause uses suspend/resume and a new recording just swaps the
//! session the callback borrows until its current read finishes.

#pragma once

#include <QAudioSink>
#include <QObject>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

#include <array>
#include <atomic>
#include <memory>
#include <optional>

#include "echo/audio/assembly.hpp"
#include "echo/audio/playback.hpp"
#include "playback_session_handoff.hpp"

namespace echo::audio {
class AssemblyPlaybackSession;
}

class PlaybackController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString errorText READ errorText NOTIFY stateChanged)
    Q_PROPERTY(bool playing READ isPlaying NOTIFY stateChanged)
    Q_PROPERTY(bool paused READ isPaused NOTIFY stateChanged)
    Q_PROPERTY(bool active READ isActive NOTIFY stateChanged)
    Q_PROPERTY(bool buffering READ isBuffering NOTIFY positionChanged)
    Q_PROPERTY(qint64 position READ position NOTIFY positionChanged)
    Q_PROPERTY(qint64 duration READ duration NOTIFY stateChanged)
    Q_PROPERTY(qreal volume READ volume WRITE setVolume NOTIFY volumeChanged)
    Q_PROPERTY(qreal momentaryLufs READ momentaryLufs NOTIFY meterChanged)
    Q_PROPERTY(qreal outputPeakDb READ outputPeakDb NOTIFY meterChanged)
    Q_PROPERTY(qreal gainReductionDb READ gainReductionDb NOTIFY meterChanged)
    Q_PROPERTY(qreal limiterReductionDb READ limiterReductionDb NOTIFY meterChanged)
    Q_PROPERTY(QVariantList assemblyTrackPeaks READ assemblyTrackPeaks NOTIFY meterChanged)
    Q_PROPERTY(QVariantMap assemblyLoudness READ assemblyLoudness NOTIFY meterChanged)

  public:
    explicit PlaybackController(QObject* parent = nullptr);
    ~PlaybackController() override;

    Q_INVOKABLE void play(const QString& path, qint64 startMillis = 0, qint64 endMillis = 0);
    bool playAssembly(
        const echo::audio::AssemblyMixPlan& plan,
        qint64 startMillis,
        std::shared_ptr<const std::atomic_bool> preparingSources
    );
    bool switchAssembly(
        const echo::audio::AssemblyMixPlan& plan,
        std::shared_ptr<const std::atomic_bool> preparingSources,
        bool alternate
    );
    void setAssemblyAuditionGains(float first, float alternate);
    Q_INVOKABLE void monitorAssemblyLoudness(int target, bool reset = false);
    QVariantMap assemblyLoudness() const {
        return assembly_loudness_;
    }
    Q_INVOKABLE void cancelAssemblySwitch();
    bool updateAssemblyMix(const echo::audio::AssemblyMixControls& controls);
    bool updateAssemblyDynamics(const echo::audio::AssemblyDynamicsEdit& edit);
    Q_INVOKABLE QVariant assemblyDynamicsGainDb(bool bus, int strip, int slot) const;
    QVariantList assemblyTrackPeaks() const {
        return assembly_track_peaks_;
    }
    QString errorText() const {
        return error_text_;
    }
    Q_INVOKABLE void playNoiseResidue(
        const QString& path,
        qint64 startMillis,
        qint64 endMillis,
        const QVariantMap& profile
    );
    Q_INVOKABLE void playSpectralBand(
        const QString& path,
        qint64 startMillis,
        qint64 endMillis,
        int lowHertz,
        int highHertz
    );
    // Compatibility entry point for the pre-Creative QML workspace. The UI
    // owner switches to the overload below when its authored draft is ready.
    Q_INVOKABLE void playAdjusted(
        const QString& path,
        qint64 trimStartMillis,
        qint64 trimEndMillis,
        qint64 fadeInMillis,
        qint64 fadeOutMillis,
        int fadeInCurve,
        int fadeOutCurve,
        int gainCentibels,
        int lowCutHertz,
        const QVariantMap& restoration,
        const QVariantMap& deHum,
        const QVariantMap& deClick,
        const QVariantMap& channelRepair,
        bool equalizerEnabled,
        const QVariantList& equalizerBands,
        bool compressorEnabled,
        int compressorThresholdCentibels,
        int compressorRatioTenths,
        int compressorAttackMillis,
        int compressorReleaseMillis,
        int compressorMakeupCentibels,
        const QVariantMap& reverb,
        bool limiterEnabled,
        int limiterCeilingCentibels,
        int limiterReleaseMillis,
        const QVariantList& effectChain,
        const QVariantList& editSegments,
        const QVariantList& effectMasks
    );
    Q_INVOKABLE void playAdjusted(
        const QString& path,
        qint64 trimStartMillis,
        qint64 trimEndMillis,
        qint64 fadeInMillis,
        qint64 fadeOutMillis,
        int fadeInCurve,
        int fadeOutCurve,
        int gainCentibels,
        int lowCutHertz,
        const QVariantMap& restoration,
        const QVariantMap& deHum,
        const QVariantMap& deClick,
        const QVariantMap& channelRepair,
        bool equalizerEnabled,
        const QVariantList& equalizerBands,
        bool compressorEnabled,
        int compressorThresholdCentibels,
        int compressorRatioTenths,
        int compressorAttackMillis,
        int compressorReleaseMillis,
        int compressorMakeupCentibels,
        const QVariantMap& reverb,
        bool limiterEnabled,
        int limiterCeilingCentibels,
        int limiterReleaseMillis,
        const QVariantList& effectChain,
        const QVariantList& editSegments,
        const QVariantList& effectMasks,
        const QVariantMap& creativeVfx,
        const QVariantMap& spectralRepair = QVariantMap{},
        qint64 initialPositionMillis = 0
    );
    Q_INVOKABLE bool updateSourceGain(int centibels);
    Q_INVOKABLE bool updateEqualizer(bool enabled, const QVariantList& equalizerBands);
    Q_INVOKABLE bool updateRestoration(const QVariantMap& restoration);
    Q_INVOKABLE bool updateDeHum(const QVariantMap& deHum);
    Q_INVOKABLE bool updateDeClick(const QVariantMap& deClick);
    Q_INVOKABLE bool updateChannelRepair(const QVariantMap& channelRepair);
    Q_INVOKABLE QVariantList
    equalizerResponse(const QVariantList& equalizerBands, int pointCount) const;
    Q_INVOKABLE bool updateCompressor(
        bool enabled,
        int thresholdCentibels,
        int ratioTenths,
        int attackMillis,
        int releaseMillis,
        int makeupCentibels
    );
    Q_INVOKABLE bool updateLimiter(bool enabled, int ceilingCentibels, int releaseMillis);
    Q_INVOKABLE bool updateReverb(const QVariantMap& reverb);
    Q_INVOKABLE bool updateCreativeVfx(const QVariantMap& creativeVfx);
    Q_INVOKABLE void togglePause();
    Q_INVOKABLE void stop();
    Q_INVOKABLE void seek(qint64 millis);
    // A requested frame keeps live-seek measurements off the preceding audio.
    Q_INVOKABLE void armFirstDeviceReadTiming(qint64 expectedFrame = -1);
    Q_INVOKABLE qint64 firstDeviceReadWallMillis() const;
    Q_INVOKABLE qint64 firstDeviceReadStartFrame() const;
    Q_INVOKABLE void
    armAuditionContinuityCheck(qint64 expectedFrame = -1, bool captureDevicePeak = false);
    Q_INVOKABLE qreal auditionDevicePeak() const;
    Q_INVOKABLE QVariantMap finishAuditionContinuityCheck();
    Q_INVOKABLE bool beginSourceGainObservation();
    Q_INVOKABLE qint64 sourceGainObservationMicros() const;
    Q_INVOKABLE QVariantMap finishSourceGainObservation();
    Q_INVOKABLE bool beginAssemblyFaderObservation(int trackIndex, int busIndex);
    Q_INVOKABLE QVariantMap finishAssemblyFaderObservation();
    Q_INVOKABLE bool beginAssemblyDynamicsObservation();
    Q_INVOKABLE QVariantList finishAssemblyDynamicsObservation();
    Q_INVOKABLE void armAssemblyColdTrace();
    Q_INVOKABLE QVariantList assemblyColdPlaybackTrace() const;

    bool isPlaying() const;
    bool isPaused() const;
    bool isActive() const;
    bool isBuffering() const;
    qint64 position() const;
    qint64 duration() const;
    qreal volume() const;
    qreal momentaryLufs() const;
    qreal outputPeakDb() const;
    qreal gainReductionDb() const;
    qreal limiterReductionDb() const;
    void setVolume(qreal volume);

  signals:
    void stateChanged();
    void assemblySwitchFinished(bool switched, bool failed, qint64 positionMillis);
    void positionChanged();
    void volumeChanged();
    void meterChanged();

  private:
    class AssemblyTransition;
    void startSession(
        const QString& path,
        const echo::audio::PlaybackAdjustment& adjustment,
        qint64 startMillis = 0
    );
    void startPositionUpdates();
    void pumpPosition();
    void fillBuffer(QSpan<float> buffer);
    void publishSession(std::shared_ptr<echo::audio::PlaybackStream> session);
    bool startStream(std::shared_ptr<echo::audio::PlaybackStream> session, qint64 startMillis);
    void checkAssemblySwitch();
    const echo::audio::AssemblyPlaybackSession* meteredAssembly() const;

    std::shared_ptr<echo::audio::PlaybackStream> current_session_;
    std::shared_ptr<AssemblyTransition> assembly_transition_;
    std::optional<std::uint64_t> deferred_switch_seek_;
    QString error_text_;
    PlaybackSessionHandoff callback_sessions_;
    std::unique_ptr<QAudioSink> sink_;
    std::atomic<qint64> first_device_read_wall_millis_{0};
    std::atomic<qint64> first_device_read_start_frame_{-1};
    std::atomic<qint64> expected_device_read_frame_{-1};
    std::atomic<bool> check_audition_continuity_{false};
    std::atomic<bool> capture_audition_device_peak_{false};
    std::atomic<float> audition_device_peak_{-1.0F};
    std::atomic<qint64> audition_missing_frames_{0};
    std::atomic<qint64> audition_first_missing_frame_{-1};
    std::atomic<qint64> audition_last_missing_frame_{-1};
    std::atomic<qint64> audition_first_missing_micros_{-1};
    std::atomic<qint64> audition_last_missing_micros_{-1};
    std::atomic<qint64> audition_expected_frame_{-1};
    std::atomic<qint64> audition_first_buffer_{-1};
    std::atomic<qint64> audition_first_read_frames_{0};
    std::atomic<qint64> audition_waiting_frames_{0};
    std::atomic<qint64> audition_last_callback_micros_{0};
    std::atomic<qint64> audition_max_callback_gap_micros_{0};
    std::atomic<qint64> audition_first_assembly_frame_{-1};
    std::atomic<qint64> audition_assembly_end_frame_{-1};
    std::atomic<qint64> audition_assembly_frame_delta_{0};
    qint64 audition_max_frame_delta_ = 0;
    int audition_switches_ = 0;
    QTimer position_timer_;
    QTimer session_cleanup_timer_;
    QTimer assembly_switch_timer_;
    qreal volume_ = 0.8;
    qreal momentary_lufs_ = -70.0;
    qreal output_peak_db_ = -70.0;
    qreal gain_reduction_db_ = 0.0;
    qreal limiter_reduction_db_ = 0.0;
    bool ended_ = false;
    QVariantList assembly_track_peaks_;
    QVariantMap assembly_loudness_;
    int assembly_loudness_target_ = -2;
    bool assembly_playing_alternate_ = false;
    std::array<float, 2> assembly_audition_gains_{1.0F, 1.0F};
    bool trace_next_assembly_ = false;
};
