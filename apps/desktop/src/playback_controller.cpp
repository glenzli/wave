//! Playback controller over Qt 6.11's callback-based QAudioSink API.
//! The audio thread fills its span from the engine ring; the
//! position timer (main thread) observes end-of-stream and drives UI state.

#include "playback_controller.hpp"
#include "echo/audio/assembly_playback.hpp"
#include "noise_profile_projection.hpp"

#include <QAudioFormat>
#include <QDateTime>
#include <QDebug>
#include <QMediaDevices>
#include <QSpan>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <limits>
#include <utility>

#include "creative_vfx_projection.hpp"
#include "parametric_equalizer_projection.hpp"
#include "playback_adjustment_projection.hpp"
#include "restoration_projection.hpp"
#include "reverb_projection.hpp"
#include "space_projection.hpp"

namespace {
constexpr int kPositionUpdateMillis = 100;
constexpr int kSourceBufferingUpdateMillis = 8;

void requestPlaybackCue(echo::audio::PlaybackStream& stream, std::uint64_t millis) {
    if (auto* source = dynamic_cast<echo::audio::PlaybackSession*>(&stream))
        source->request_seek(millis);
    else
        stream.seek(millis);
}
} // namespace

class PlaybackController::AssemblyTransition final : public echo::audio::PlaybackStream {
  public:
    enum class State { Waiting, Blending, Switched, Cancelled, Failed };

    AssemblyTransition(
        std::shared_ptr<echo::audio::AssemblyPlaybackSession> current,
        std::shared_ptr<echo::audio::AssemblyPlaybackSession> target,
        bool targetAlternate
    ) :
        current_(std::move(current)), target_(std::move(target)),
        target_alternate_(targetAlternate) {}

    void setAuditionGains(const std::array<float, 2>& gains) {
        current_->set_audition_gain(gains[!target_alternate_]);
        target_->set_audition_gain(gains[target_alternate_]);
    }
    void monitorLoudness(int target, bool reset) {
        current_->monitor_loudness(target, reset);
        target_->monitor_loudness(target, reset);
    }
    bool targetAlternate() const {
        return target_alternate_;
    }

    std::size_t read(float* output, std::size_t frames) override {
        if (seek_pending_.load(std::memory_order_acquire))
            return 0;
        const auto count = readMix(output, frames);
        return seek_pending_.load(std::memory_order_acquire) ? 0 : count;
    }

    void cancelForSeek() {
        // A device callback already blending can finish without publishing old audio.
        seek_pending_.store(true, std::memory_order_release);
        cancel();
    }

    State state() const {
        return state_.load();
    }
    void cancel(State result = State::Cancelled) {
        auto waiting = State::Waiting;
        state_.compare_exchange_strong(waiting, result);
    }
    bool targetUnavailable() const {
        const auto frame = current_->handoff_frame();
        return !target_->error().empty() || (frame && *frame >= target_->output_frame_count());
    }
    const std::shared_ptr<echo::audio::AssemblyPlaybackSession>& active() const {
        return state() == State::Switched ? target_ : current_;
    }
    qint64 switchTime() const {
        return switch_time_;
    }
    qint64 switchPositionMillis() const {
        return static_cast<qint64>(switch_frame_ / 48);
    }
    qint64 frameDelta() const {
        return frame_delta_;
    }
    void pause() override {
        active()->pause();
    }
    void resume() override {
        active()->resume();
    }
    void stop() override {
        cancel();
        target_->stop();
        current_->stop();
    }
    void seek(std::uint64_t millis) override {
        active()->seek(millis);
    }
    bool is_paused() const override {
        return active()->is_paused();
    }
    bool is_stopped() const override {
        return active()->is_stopped();
    }
    bool is_ended() const override {
        return active()->is_ended();
    }
    std::uint64_t position_millis() const override {
        return active()->position_millis();
    }
    std::uint64_t duration_millis() const override {
        return active()->duration_millis();
    }
    std::uint64_t output_frame_count() const override {
        return active()->output_frame_count();
    }
    std::uint32_t sample_rate() const override {
        return current_->sample_rate();
    }
    std::uint32_t channel_count() const override {
        return current_->channel_count();
    }
    std::size_t buffered_frames() const override {
        return active()->buffered_frames();
    }
    echo::audio::PlaybackMeterSnapshot meter_snapshot() const override {
        return active()->meter_snapshot();
    }
    std::string error() const override {
        return active()->error();
    }

  private:
    std::size_t readMix(float* output, std::size_t frames) {
        if (state() == State::Switched)
            return target_->read(output, frames);
        if (state() == State::Waiting) {
            const auto first_frame = current_->handoff_frame();
            constexpr std::size_t cushion_frames = 1920;
            const auto ready =
                first_frame ? target_->read_aligned(output, frames, *first_frame, cushion_frames)
                            : 0;
            auto waiting = State::Waiting;
            if (ready && state_.compare_exchange_strong(waiting, State::Blending)) {
                constexpr std::size_t fade_frames = 240;
                std::array<float, fade_frames * 2> previous;
                const auto blend = current_->read(previous.data(), std::min(ready, fade_frames));
                for (std::size_t frame = 0; frame < blend; ++frame) {
                    const auto weight =
                        blend > 1 ? static_cast<float>(frame) / static_cast<float>(blend - 1)
                                  : 1.0F;
                    for (std::size_t ch = 0; ch < 2; ++ch) {
                        const auto sample = frame * 2 + ch;
                        output[sample] = std::lerp(previous[sample], output[sample], weight);
                    }
                }
                switch_frame_ = target_->position_frames() - ready;
                frame_delta_ =
                    static_cast<qint64>(switch_frame_) - static_cast<qint64>(*first_frame);
                switch_time_ = QDateTime::currentMSecsSinceEpoch();
                state_.store(State::Switched);
                return ready;
            }
        }
        return current_->read(output, frames);
    }

    const std::shared_ptr<echo::audio::AssemblyPlaybackSession> current_;
    const std::shared_ptr<echo::audio::AssemblyPlaybackSession> target_;
    const bool target_alternate_;
    std::atomic<State> state_{State::Waiting};
    std::atomic_bool seek_pending_{false};
    // The callback publishes the handoff timing before changing the state to Switched.
    qint64 switch_time_ = 0;
    qint64 frame_delta_ = 0;
    std::uint64_t switch_frame_ = 0;
};

PlaybackController::PlaybackController(QObject* parent) : QObject(parent) {
    position_timer_.setInterval(kPositionUpdateMillis);
    connect(&position_timer_, &QTimer::timeout, this, &PlaybackController::pumpPosition);
    session_cleanup_timer_.setInterval(100);
    connect(&session_cleanup_timer_, &QTimer::timeout, this, [this] {
        if (callback_sessions_.collectRetired())
            session_cleanup_timer_.stop();
    });
    assembly_switch_timer_.setInterval(8);
    assembly_switch_timer_.setTimerType(Qt::PreciseTimer);
    connect(
        &assembly_switch_timer_,
        &QTimer::timeout,
        this,
        &PlaybackController::checkAssemblySwitch
    );
}

PlaybackController::~PlaybackController() {
    // Quiesce the device before releasing the callback's borrowing owner.
    position_timer_.stop();
    session_cleanup_timer_.stop();
    assembly_switch_timer_.stop();
    if (sink_ != nullptr) {
        sink_->stop();
        sink_.reset();
    }
    current_session_.reset();
    (void)callback_sessions_.publish(nullptr);
}

void PlaybackController::play(const QString& path, qint64 startMillis, qint64 endMillis) {
    echo::audio::PlaybackAdjustment adjustment;
    if (endMillis > 0)
        adjustment.trim_end_millis = static_cast<std::uint64_t>(endMillis);
    startSession(path, adjustment, startMillis);
}

void PlaybackController::playNoiseResidue(
    const QString& path,
    qint64 startMillis,
    qint64 endMillis,
    const QVariantMap& profile
) {
    auto noise = NoiseProfileProjection::fromQml(profile);
    if (!noise || startMillis < 0 || endMillis <= startMillis)
        return;
    noise->enabled = true;
    noise->residue = true;
    echo::audio::PlaybackAdjustment adjustment;
    adjustment.trim_start_millis = static_cast<std::uint64_t>(startMillis);
    adjustment.trim_end_millis = static_cast<std::uint64_t>(endMillis);
    adjustment.profiled_noise_reduction = std::move(noise);
    startSession(path, adjustment);
}

void PlaybackController::playSpectralBand(
    const QString& path,
    qint64 startMillis,
    qint64 endMillis,
    int lowHertz,
    int highHertz
) {
    if (startMillis < 0 || endMillis <= startMillis || lowHertz < 20 || highHertz > 24'000
        || lowHertz >= highHertz)
        return;
    echo::audio::PlaybackAdjustment adjustment;
    adjustment.trim_start_millis = static_cast<std::uint64_t>(startMillis);
    adjustment.trim_end_millis = static_cast<std::uint64_t>(endMillis);
    adjustment.fade_in_millis = std::min<qint64>(5, (endMillis - startMillis) / 2);
    adjustment.fade_out_millis = adjustment.fade_in_millis;
    if (lowHertz > 20)
        adjustment.spectral_repair.push_back(
            {0,
             static_cast<std::uint64_t>(endMillis),
             20,
             static_cast<std::uint16_t>(lowHertz),
             9600,
             0,
             0}
        );
    if (highHertz < 24'000)
        adjustment.spectral_repair.push_back(
            {0,
             static_cast<std::uint64_t>(endMillis),
             static_cast<std::uint16_t>(highHertz),
             24'000,
             9600,
             0,
             0}
        );
    startSession(path, adjustment);
}

void PlaybackController::playAdjusted(
    const QString& path,
    qint64 trimStartMillis,
    qint64 trimEndMillis,
    qint64 fadeInMillis,
    qint64 fadeOutMillis,
    int fadeInCurve,
    int fadeOutCurve,
    int gainCentibels,
    int lowCutHertz,
    const QVariantMap& restorationValue,
    const QVariantMap& deHumValue,
    const QVariantMap& deClickValue,
    const QVariantMap& channelRepairValue,
    bool equalizerEnabled,
    const QVariantList& equalizerBands,
    bool compressorEnabled,
    int compressorThresholdCentibels,
    int compressorRatioTenths,
    int compressorAttackMillis,
    int compressorReleaseMillis,
    int compressorMakeupCentibels,
    const QVariantMap& reverbValue,
    bool limiterEnabled,
    int limiterCeilingCentibels,
    int limiterReleaseMillis,
    const QVariantList& effectChain,
    const QVariantList& editSegments,
    const QVariantList& effectMasks
) {
    playAdjusted(
        path,
        trimStartMillis,
        trimEndMillis,
        fadeInMillis,
        fadeOutMillis,
        fadeInCurve,
        fadeOutCurve,
        gainCentibels,
        lowCutHertz,
        restorationValue,
        deHumValue,
        deClickValue,
        channelRepairValue,
        equalizerEnabled,
        equalizerBands,
        compressorEnabled,
        compressorThresholdCentibels,
        compressorRatioTenths,
        compressorAttackMillis,
        compressorReleaseMillis,
        compressorMakeupCentibels,
        reverbValue,
        limiterEnabled,
        limiterCeilingCentibels,
        limiterReleaseMillis,
        effectChain,
        editSegments,
        effectMasks,
        {}
    );
}

void PlaybackController::playAdjusted(
    const QString& path,
    qint64 trimStartMillis,
    qint64 trimEndMillis,
    qint64 fadeInMillis,
    qint64 fadeOutMillis,
    int fadeInCurve,
    int fadeOutCurve,
    int gainCentibels,
    int lowCutHertz,
    const QVariantMap& restorationValue,
    const QVariantMap& deHumValue,
    const QVariantMap& deClickValue,
    const QVariantMap& channelRepairValue,
    bool equalizerEnabled,
    const QVariantList& equalizerBands,
    bool compressorEnabled,
    int compressorThresholdCentibels,
    int compressorRatioTenths,
    int compressorAttackMillis,
    int compressorReleaseMillis,
    int compressorMakeupCentibels,
    const QVariantMap& reverbValue,
    bool limiterEnabled,
    int limiterCeilingCentibels,
    int limiterReleaseMillis,
    const QVariantList& effectChain,
    const QVariantList& editSegments,
    const QVariantList& effectMasks,
    const QVariantMap& creativeVfxValue,
    const QVariantMap& spectralRepair,
    qint64 initialPositionMillis
) {
    const auto adjustment = PlaybackAdjustmentProjection::fromQml(
        trimStartMillis,
        trimEndMillis,
        fadeInMillis,
        fadeOutMillis,
        fadeInCurve,
        fadeOutCurve,
        gainCentibels,
        lowCutHertz,
        restorationValue,
        deHumValue,
        deClickValue,
        channelRepairValue,
        equalizerEnabled,
        equalizerBands,
        compressorEnabled,
        compressorThresholdCentibels,
        compressorRatioTenths,
        compressorAttackMillis,
        compressorReleaseMillis,
        compressorMakeupCentibels,
        reverbValue,
        limiterEnabled,
        limiterCeilingCentibels,
        limiterReleaseMillis,
        effectChain,
        editSegments,
        effectMasks,
        creativeVfxValue,
        spectralRepair
    );
    if (!adjustment.has_value()) {
        qWarning("invalid playback adjustment");
        return;
    }
    startSession(path, *adjustment, initialPositionMillis);
}

bool PlaybackController::updateSourceGain(int centibels) {
    const auto source = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    return source && source->update_source_gain(centibels);
}

bool PlaybackController::beginSourceGainObservation() {
    auto* source = dynamic_cast<echo::audio::PlaybackSession*>(current_session_.get());
    return source && source->begin_source_gain_observation();
}

qint64 PlaybackController::sourceGainObservationMicros() const {
    return std::chrono::duration_cast<std::chrono::microseconds>(
               std::chrono::steady_clock::now().time_since_epoch()
    )
        .count();
}

namespace {
QVariantMap gainObservationValues(const echo::audio::SourceGainObservation& observation) {
    QVariantList changes;
    for (const auto& change : observation.changes) {
        changes.push_back(
            QVariantMap{
                {QStringLiteral("centibels"),
                 static_cast<int>(std::lround(2000 * std::log10(change.gain_amplitude)))},
                {QStringLiteral("frame"), static_cast<qint64>(change.source_frame)},
                {QStringLiteral("processingMicros"), static_cast<qint64>(change.processing_micros)},
                {QStringLiteral("readyMicros"), static_cast<qint64>(change.ready_micros)},
                {QStringLiteral("deviceMicros"), static_cast<qint64>(change.device_read_micros)},
                {QStringLiteral("queuedFrames"), static_cast<qint64>(change.queued_frames)},
                {QStringLiteral("deviceFrameOffset"),
                 static_cast<qint64>(change.device_frame_offset)},
            }
        );
    }
    return {
        {QStringLiteral("changes"), changes},
        {QStringLiteral("peak"), observation.peak},
        {QStringLiteral("maxSampleStep"), observation.max_sample_step},
        {QStringLiteral("nonfinite"), static_cast<qint64>(observation.nonfinite_samples)},
    };
}
} // namespace

QVariantMap PlaybackController::finishSourceGainObservation() {
    auto* source = dynamic_cast<echo::audio::PlaybackSession*>(current_session_.get());
    return source ? gainObservationValues(source->finish_source_gain_observation()) : QVariantMap{};
}

bool PlaybackController::beginAssemblyFaderObservation(int trackIndex, int busIndex) {
    auto* assembly = dynamic_cast<echo::audio::AssemblyPlaybackSession*>(current_session_.get());
    return assembly && trackIndex >= 0 && busIndex >= 0
           && assembly->begin_fader_observation(
               static_cast<std::size_t>(trackIndex),
               static_cast<std::size_t>(busIndex)
           );
}

QVariantMap PlaybackController::finishAssemblyFaderObservation() {
    auto* assembly = dynamic_cast<echo::audio::AssemblyPlaybackSession*>(current_session_.get());
    if (!assembly)
        return {};
    const auto observation = assembly->finish_fader_observation();
    return {
        {QStringLiteral("track"), gainObservationValues(observation.track)},
        {QStringLiteral("bus"), gainObservationValues(observation.bus)},
    };
}

bool PlaybackController::beginAssemblyDynamicsObservation() {
    auto* assembly = dynamic_cast<echo::audio::AssemblyPlaybackSession*>(current_session_.get());
    return assembly && assembly->begin_dynamics_observation();
}

QVariantList PlaybackController::finishAssemblyDynamicsObservation() {
    auto* assembly = dynamic_cast<echo::audio::AssemblyPlaybackSession*>(current_session_.get());
    QVariantList result;
    if (!assembly)
        return result;
    for (const auto& timing : assembly->finish_dynamics_observation()) {
        result.push_back(
            QVariantMap{
                {QStringLiteral("bus"), timing.address.bus},
                {QStringLiteral("strip"), static_cast<qsizetype>(timing.address.strip)},
                {QStringLiteral("slot"), static_cast<qsizetype>(timing.address.slot)},
                {QStringLiteral("frame"), static_cast<qulonglong>(timing.frame)},
                {QStringLiteral("queuedFrames"), static_cast<qulonglong>(timing.queued_frames)},
                {QStringLiteral("submittedMicros"),
                 static_cast<qlonglong>(timing.submitted_micros)},
                {QStringLiteral("processingMicros"),
                 static_cast<qlonglong>(timing.processing_micros)},
                {QStringLiteral("readyMicros"), static_cast<qlonglong>(timing.ready_micros)},
                {QStringLiteral("deviceMicros"), static_cast<qlonglong>(timing.device_micros)},
                {QStringLiteral("deviceFrameOffset"),
                 static_cast<qulonglong>(timing.device_frame_offset)}
            }
        );
    }
    return result;
}

bool PlaybackController::updateRestoration(const QVariantMap& restorationValue) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    const auto restoration = RestorationProjection::fromQml(restorationValue);
    if (session == nullptr || !restoration.has_value()) {
        return false;
    }
    try {
        session->update_restoration(*restoration);
    } catch (const std::exception& error) {
        qWarning("cannot update playback restoration: %s", error.what());
        return false;
    }
    return true;
}

bool PlaybackController::updateDeHum(const QVariantMap& deHumValue) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    const auto adjustment = PlaybackAdjustmentProjection::deHumFromQml(deHumValue);
    if (session == nullptr || !adjustment.has_value()) {
        return false;
    }
    try {
        session->update_de_hum(*adjustment);
    } catch (const std::exception& error) {
        qWarning("cannot update playback de-hum: %s", error.what());
        return false;
    }
    return true;
}

bool PlaybackController::updateDeClick(const QVariantMap& deClickValue) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    const auto adjustment = PlaybackAdjustmentProjection::deClickFromQml(deClickValue);
    if (session == nullptr || !adjustment.has_value()) {
        return false;
    }
    try {
        session->update_de_click(*adjustment);
    } catch (const std::exception& error) {
        qWarning("cannot update playback de-click: %s", error.what());
        return false;
    }
    return true;
}

bool PlaybackController::updateChannelRepair(const QVariantMap& channelRepairValue) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    const auto adjustment = PlaybackAdjustmentProjection::channelRepairFromQml(channelRepairValue);
    if (session == nullptr || !adjustment.has_value()) {
        return false;
    }
    try {
        session->update_channel_repair(*adjustment);
    } catch (const std::exception& error) {
        qWarning("cannot update playback channel repair: %s", error.what());
        return false;
    }
    return true;
}

bool PlaybackController::updateReverb(const QVariantMap& reverbValue) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    const auto reverb = ReverbProjection::fromQml(reverbValue);
    const auto space =
        reverb.has_value() ? SpaceProjection::fromQml(reverbValue, *reverb) : std::nullopt;
    if (session == nullptr || !space.has_value()) {
        return false;
    }
    try {
        session->update_space(*space);
    } catch (const std::exception& error) {
        qWarning("cannot update playback reverb: %s", error.what());
        return false;
    }
    return true;
}

bool PlaybackController::updateCreativeVfx(const QVariantMap& creativeVfxValue) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    const auto creative_vfx = CreativeVfxProjection::fromQml(creativeVfxValue);
    if (session == nullptr || !creative_vfx.has_value()) {
        return false;
    }
    try {
        session->update_creative_vfx(*creative_vfx);
    } catch (const std::exception& error) {
        qWarning("cannot update playback creative VFX: %s", error.what());
        return false;
    }
    return true;
}

bool PlaybackController::updateEqualizer(bool enabled, const QVariantList& equalizerBands) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    auto equalizer = ParametricEqualizerProjection::fromQml(equalizerBands);
    if (session == nullptr || !equalizer.has_value()) {
        return false;
    }
    equalizer->enabled = enabled;
    try {
        session->update_equalizer(*equalizer);
    } catch (const std::exception& error) {
        qWarning("cannot update playback equalizer: %s", error.what());
        return false;
    }
    return true;
}

QVariantList
PlaybackController::equalizerResponse(const QVariantList& equalizerBands, int pointCount) const {
    const auto equalizer = ParametricEqualizerProjection::fromQml(equalizerBands);
    return equalizer.has_value()
               ? ParametricEqualizerProjection::responseCurve(*equalizer, pointCount)
               : QVariantList{};
}

bool PlaybackController::updateCompressor(
    bool enabled,
    int thresholdCentibels,
    int ratioTenths,
    int attackMillis,
    int releaseMillis,
    int makeupCentibels
) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    if (session == nullptr || thresholdCentibels < -6000 || thresholdCentibels > 0
        || ratioTenths < 10 || ratioTenths > 200 || attackMillis < 1 || attackMillis > 200
        || releaseMillis < 20 || releaseMillis > 2000 || makeupCentibels < 0
        || makeupCentibels > 2400) {
        return false;
    }
    try {
        session->update_compressor({
            .enabled = enabled,
            .threshold_centibels = static_cast<std::int16_t>(thresholdCentibels),
            .ratio_tenths = static_cast<std::uint16_t>(ratioTenths),
            .attack_millis = static_cast<std::uint16_t>(attackMillis),
            .release_millis = static_cast<std::uint16_t>(releaseMillis),
            .makeup_centibels = static_cast<std::int16_t>(makeupCentibels),
        });
    } catch (const std::exception& error) {
        qWarning("cannot update playback compressor: %s", error.what());
        return false;
    }
    return true;
}

bool PlaybackController::updateLimiter(bool enabled, int ceilingCentibels, int releaseMillis) {
    const auto session = std::dynamic_pointer_cast<echo::audio::PlaybackSession>(current_session_);
    if (session == nullptr || ceilingCentibels < -600 || ceilingCentibels > 0 || releaseMillis < 20
        || releaseMillis > 1000) {
        return false;
    }
    try {
        session->update_limiter({
            .enabled = enabled,
            .ceiling_centibels = static_cast<std::int16_t>(ceilingCentibels),
            .release_millis = static_cast<std::uint16_t>(releaseMillis),
        });
    } catch (const std::exception& error) {
        qWarning("cannot update playback limiter: %s", error.what());
        return false;
    }
    return true;
}

void PlaybackController::startSession(
    const QString& path,
    const echo::audio::PlaybackAdjustment& adjustment,
    qint64 startMillis
) {
    std::shared_ptr<echo::audio::PlaybackSession> session;
    try {
        session = std::make_shared<echo::audio::PlaybackSession>(
            path.toStdString(),
            adjustment,
            echo::audio::PlaybackPipelineOptions{.low_latency_device_buffering = true}
        );
    } catch (const std::exception& error) {
        qWarning("cannot open %s: %s", qPrintable(path), error.what());
        error_text_ = tr("Could not play this audio. Check that its source is available.");
        stop();
        return;
    }

    startStream(std::move(session), startMillis);
}

bool PlaybackController::playAssembly(
    const echo::audio::AssemblyMixPlan& plan,
    qint64 startMillis,
    std::shared_ptr<const std::atomic_bool> preparingSources
) {
    try {
        assembly_playing_alternate_ = false;
        return startStream(
            std::make_shared<echo::audio::AssemblyPlaybackSession>(
                plan,
                true,
                static_cast<std::uint64_t>(std::max<qint64>(0, startMillis)),
                echo::audio::AssemblyPlaybackSession::Mode::Device,
                std::move(preparingSources),
                assembly_loudness_target_,
                assembly_audition_gains_[0],
                std::exchange(trace_next_assembly_, false)
            ),
            0
        );
    } catch (const std::exception& error) {
        qWarning("cannot start assembly playback: %s", error.what());
        error_text_ = tr("Could not play the mix. Check that its sources are available.");
        emit stateChanged();
        return false;
    }
}

bool PlaybackController::switchAssembly(
    const echo::audio::AssemblyMixPlan& plan,
    std::shared_ptr<const std::atomic_bool> preparingSources,
    bool alternate
) {
    const auto current =
        std::dynamic_pointer_cast<echo::audio::AssemblyPlaybackSession>(current_session_);
    if (!current || !isPlaying() || alternate == assembly_playing_alternate_)
        return false;
    try {
        const auto start = current->handoff_start_millis();
        auto target = std::make_shared<echo::audio::AssemblyPlaybackSession>(
            plan,
            true,
            start,
            echo::audio::AssemblyPlaybackSession::Mode::StandbyDevice,
            std::move(preparingSources),
            assembly_loudness_target_,
            assembly_audition_gains_[alternate]
        );
        if (start >= target->duration_millis())
            return false;
        assembly_transition_ =
            std::make_shared<AssemblyTransition>(current, std::move(target), alternate);
        publishSession(assembly_transition_);
        assembly_switch_timer_.start();
        return true;
    } catch (const std::exception& error) {
        qWarning("cannot switch assembly playback: %s", error.what());
        return false;
    }
}

void PlaybackController::cancelAssemblySwitch() {
    if (assembly_transition_) {
        assembly_transition_->cancel();
        checkAssemblySwitch();
    }
}

void PlaybackController::checkAssemblySwitch() {
    using State = AssemblyTransition::State;
    const auto transition = assembly_transition_;
    if (!transition)
        return;
    if (transition->state() == State::Waiting && transition->targetUnavailable())
        transition->cancel(State::Failed);
    const auto state = transition->state();
    if (state == State::Waiting || state == State::Blending)
        return;
    assembly_switch_timer_.stop();
    assembly_transition_.reset();
    const auto seek = std::exchange(deferred_switch_seek_, std::nullopt);
    const bool switched = state == State::Switched;
    if (switched)
        assembly_playing_alternate_ = transition->targetAlternate();
    if ((switched || seek) && ended_) {
        ended_ = false;
        position_timer_.start(kPositionUpdateMillis);
    }
    if (switched && !seek) {
        first_device_read_wall_millis_.store(transition->switchTime(), std::memory_order_relaxed);
        if (check_audition_continuity_.load(std::memory_order_relaxed)) {
            ++audition_switches_;
            audition_max_frame_delta_ =
                std::max(audition_max_frame_delta_, std::abs(transition->frameDelta()));
        }
    }
    const auto& active = transition->active();
    auto position = transition->switchPositionMillis();
    if (seek) {
        // The QML listener may retry the switch as soon as we report completion.
        // Apply the latest position before publishing the chosen stream.
        active->seek(*seek);
        position = static_cast<qint64>(active->handoff_start_millis());
    }
    publishSession(active);
    emit assemblySwitchFinished(switched, state == State::Failed, position);
    emit positionChanged();
    emit stateChanged();
}

bool PlaybackController::updateAssemblyMix(const echo::audio::AssemblyMixControls& controls) {
    const auto assembly =
        std::dynamic_pointer_cast<echo::audio::AssemblyPlaybackSession>(current_session_);
    return assembly && assembly->update_mix(controls);
}

bool PlaybackController::updateAssemblyDynamics(const echo::audio::AssemblyDynamicsEdit& edit) {
    auto* assembly = dynamic_cast<echo::audio::AssemblyPlaybackSession*>(current_session_.get());
    return assembly && assembly->update_dynamics(edit);
}

const echo::audio::AssemblyPlaybackSession* PlaybackController::meteredAssembly() const {
    return assembly_transition_
               ? assembly_transition_->active().get()
               : dynamic_cast<const echo::audio::AssemblyPlaybackSession*>(current_session_.get());
}

void PlaybackController::armAssemblyColdTrace() {
    trace_next_assembly_ = true;
}

QVariantList PlaybackController::assemblyColdPlaybackTrace() const {
    const auto* session = meteredAssembly();
    if (!session)
        return {};
    QVariantList trace;
    for (const auto& block : session->cold_playback_trace()) {
        trace.push_back(
            QVariantMap{
                {QStringLiteral("beginMicros"), static_cast<qint64>(block.begin_micros)},
                {QStringLiteral("mixMicros"), static_cast<qint64>(block.mix_micros)},
                {QStringLiteral("mixedMicros"), static_cast<qint64>(block.mixed_micros)},
                {QStringLiteral("readyMicros"), static_cast<qint64>(block.ready_micros)},
                {QStringLiteral("firstFrame"), static_cast<qulonglong>(block.first_frame)},
                {QStringLiteral("frames"), static_cast<qulonglong>(block.frames)},
                {QStringLiteral("queuedFrames"), static_cast<qulonglong>(block.queued_frames)},
                {QStringLiteral("waitMicros"), static_cast<qulonglong>(block.source.wait_micros)},
                {QStringLiteral("longestWaitMicros"),
                 static_cast<qulonglong>(block.source.longest_wait_micros)},
                {QStringLiteral("waitedUntilByte"),
                 static_cast<qulonglong>(block.source.waited_until_byte)},
                {QStringLiteral("readMicros"), static_cast<qulonglong>(block.source.read_micros)},
                {QStringLiteral("fileBytes"), static_cast<qulonglong>(block.source.file_bytes)},
                {QStringLiteral("retainedBytes"),
                 static_cast<qulonglong>(block.source.retained_bytes)},
                {QStringLiteral("preparing"), block.preparing},
            }
        );
    }
    return trace;
}

void PlaybackController::setAssemblyAuditionGains(float first, float alternate) {
    assembly_audition_gains_ = {first, alternate};
    if (assembly_transition_)
        assembly_transition_->setAuditionGains(assembly_audition_gains_);
    else if (
        auto* stream = dynamic_cast<echo::audio::AssemblyPlaybackSession*>(current_session_.get())
    )
        stream->set_audition_gain(assembly_audition_gains_[assembly_playing_alternate_]);
}

void PlaybackController::monitorAssemblyLoudness(int target, bool reset) {
    if (target == assembly_loudness_target_ && !reset)
        return;
    assembly_loudness_target_ = target;
    if (assembly_transition_)
        assembly_transition_->monitorLoudness(target, reset);
    else if (
        auto* stream = dynamic_cast<echo::audio::AssemblyPlaybackSession*>(current_session_.get())
    )
        stream->monitor_loudness(target, reset);
    assembly_loudness_.clear();
    emit meterChanged();
}

QVariant PlaybackController::assemblyDynamicsGainDb(bool bus, int strip, int slot) const {
    if (strip < 0 || slot < 0 || !isActive())
        return {};
    const auto* assembly = meteredAssembly();
    if (!assembly)
        return {};
    const auto gain = assembly->dynamics_gain_db(
        {bus, static_cast<std::size_t>(strip), static_cast<std::size_t>(slot)}
    );
    return gain ? QVariant{*gain} : QVariant{};
}

bool PlaybackController::startStream(
    std::shared_ptr<echo::audio::PlaybackStream> session,
    qint64 startMillis
) {
    assembly_track_peaks_.clear();
    if (!assembly_loudness_.isEmpty()) {
        assembly_loudness_.clear();
        emit meterChanged();
    }
    error_text_.clear();
    // Set the destination before the audio callback can borrow the new session.
    if (startMillis > 0)
        requestPlaybackCue(*session, static_cast<std::uint64_t>(startMillis));
    // Stop its producer before publication. The handoff preserves an old
    // session only while an in-flight callback might still read from it.
    if (current_session_ != nullptr) {
        current_session_->stop();
    }
    assembly_switch_timer_.stop();
    assembly_transition_.reset();
    deferred_switch_seek_.reset();
    publishSession(session);

    if (sink_ == nullptr) {
        const QAudioDevice output = QMediaDevices::defaultAudioOutput();
        QAudioFormat format;
        format.setSampleRate(static_cast<int>(session->sample_rate()));
        format.setChannelCount(static_cast<int>(session->channel_count()));
        format.setSampleFormat(QAudioFormat::Float);
        if (!output.isFormatSupported(format)) {
            qWarning(
                "audio format Float %dHz x%d unsupported",
                format.sampleRate(),
                format.channelCount()
            );
            publishSession(nullptr);
            error_text_ = tr("The audio output device does not support this format.");
            emit stateChanged();
            return false;
        }
        sink_ = std::make_unique<QAudioSink>(output, format);
        sink_->setVolume(volume_);
        sink_->start([this](QSpan<float> buffer) { fillBuffer(buffer); });
    } else if (sink_->state() == QAudio::SuspendedState) {
        sink_->resume();
    }

    ended_ = false;
    momentary_lufs_ = -70.0;
    output_peak_db_ = -70.0;
    gain_reduction_db_ = 0.0;
    limiter_reduction_db_ = 0.0;
    startPositionUpdates();
    emit stateChanged();
    emit meterChanged();
    return true;
}

void PlaybackController::publishSession(std::shared_ptr<echo::audio::PlaybackStream> session) {
    current_session_ = session;
    if (callback_sessions_.publish(std::move(session)))
        session_cleanup_timer_.stop();
    else
        session_cleanup_timer_.start();
}

void PlaybackController::fillBuffer(QSpan<float> buffer) {
    const auto read = callback_sessions_.read();
    echo::audio::PlaybackStream* const session = read.session();
    const std::size_t count = static_cast<std::size_t>(buffer.size());
    const bool check_continuity = check_audition_continuity_.load(std::memory_order_acquire);
    const auto probe_target =
        check_continuity ? audition_expected_frame_.load(std::memory_order_relaxed) : -1;
    const bool awaiting_target =
        probe_target >= 0 && audition_first_buffer_.load(std::memory_order_relaxed) < 0;
    if (session == nullptr) {
        if (check_continuity) {
            auto& missing = awaiting_target ? audition_waiting_frames_ : audition_missing_frames_;
            missing.fetch_add(static_cast<qint64>(count / 2), std::memory_order_relaxed);
        }
        std::fill(buffer.begin(), buffer.end(), 0.0F);
        return;
    }
    // The span holds interleaved samples; the engine reads FRAMES, so the
    // frame budget is samples / channels. Passing the sample count as the
    // frame count overflows the span by `channels` (heap corruption).
    const std::size_t channels = static_cast<std::size_t>(session->channel_count());
    auto timing = first_device_read_wall_millis_.load(std::memory_order_acquire);
    const auto expected_frame =
        timing < 0 ? expected_device_read_frame_.load(std::memory_order_relaxed) : -1;
    const auto queued_frames = awaiting_target ? session->buffered_frames() : 0;
    const auto unknown_frame = std::numeric_limits<std::uint64_t>::max();
    auto first_source_frame = unknown_frame;
    auto* source = timing < 0 || awaiting_target
                       ? dynamic_cast<echo::audio::PlaybackSession*>(session)
                       : nullptr;
    const auto* assembly = timing < 0 || probe_target >= 0
                               ? dynamic_cast<const echo::audio::AssemblyPlaybackSession*>(session)
                               : nullptr;
    const std::size_t frames =
        source ? source->read(buffer.data(), count / channels, &first_source_frame)
               : session->read(buffer.data(), count / channels);
    qint64 first_frame = -1;
    if (frames != 0) {
        if (first_source_frame != unknown_frame) {
            first_frame = static_cast<qint64>(first_source_frame);
        } else if (assembly) {
            const auto end = assembly->position_frames();
            if (end >= frames)
                first_frame = static_cast<qint64>(end - frames);
        }
    }
    if (check_continuity) {
        if (probe_target >= 0 && assembly && first_frame >= 0) {
            const auto previous_end = audition_assembly_end_frame_.exchange(
                first_frame + static_cast<qint64>(frames),
                std::memory_order_relaxed
            );
            if (previous_end < 0)
                audition_first_assembly_frame_.store(first_frame, std::memory_order_relaxed);
            const auto expected = previous_end < 0 ? probe_target : previous_end;
            const auto delta = std::abs(first_frame - expected);
            if (delta > audition_assembly_frame_delta_.load(std::memory_order_relaxed))
                audition_assembly_frame_delta_.store(delta, std::memory_order_relaxed);
        }
        const bool first_target_read = awaiting_target && first_frame == probe_target;
        if (first_target_read) {
            audition_first_buffer_.store(queued_frames, std::memory_order_relaxed);
            audition_first_read_frames_.store(frames, std::memory_order_relaxed);
        }
        if (!awaiting_target || first_target_read) {
            const auto now = std::chrono::duration_cast<std::chrono::microseconds>(
                                 std::chrono::steady_clock::now().time_since_epoch()
            )
                                 .count();
            const auto last =
                audition_last_callback_micros_.exchange(now, std::memory_order_relaxed);
            if (last > 0)
                audition_max_callback_gap_micros_.store(
                    std::max<qint64>(
                        now - last,
                        audition_max_callback_gap_micros_.load(std::memory_order_relaxed)
                    ),
                    std::memory_order_relaxed
                );
        }
        if (frames < count / channels && !session->is_ended()) {
            auto& missing = awaiting_target && !first_target_read ? audition_waiting_frames_
                                                                  : audition_missing_frames_;
            const auto previous = missing.fetch_add(
                static_cast<qint64>(count / channels - frames),
                std::memory_order_relaxed
            );
            if (!awaiting_target || first_target_read) {
                if (const auto* assembly =
                        dynamic_cast<const echo::audio::AssemblyPlaybackSession*>(session)) {
                    const auto next = static_cast<qint64>(assembly->position_frames());
                    const auto micros = sourceGainObservationMicros();
                    if (!previous) {
                        audition_first_missing_frame_.store(next, std::memory_order_relaxed);
                        audition_first_missing_micros_.store(micros, std::memory_order_relaxed);
                    }
                    audition_last_missing_frame_.store(next, std::memory_order_relaxed);
                    audition_last_missing_micros_.store(micros, std::memory_order_relaxed);
                }
            }
        }
        if (frames != 0 && capture_audition_device_peak_.load(std::memory_order_relaxed)) {
            float peak = 0.0F;
            for (std::size_t i = 0; i < frames * channels; ++i)
                peak = std::max(peak, std::abs(buffer[static_cast<qsizetype>(i)]));
            audition_device_peak_.store(peak, std::memory_order_relaxed);
        }
    }
    if (timing < 0 && frames != 0) {
        if (expected_frame < 0 || first_frame == expected_frame) {
            first_device_read_start_frame_.store(first_frame, std::memory_order_relaxed);
            first_device_read_wall_millis_.compare_exchange_strong(
                timing,
                QDateTime::currentMSecsSinceEpoch(),
                std::memory_order_release
            );
        }
    }
    std::fill(buffer.begin() + static_cast<qint64>(frames * channels), buffer.end(), 0.0F);
}

void PlaybackController::togglePause() {
    const auto session = current_session_;
    if (session == nullptr || sink_ == nullptr) {
        return;
    }
    if (session->is_paused()) {
        session->resume();
        sink_->resume();
        startPositionUpdates();
    } else {
        sink_->suspend();
        session->pause();
    }
    emit stateChanged();
}

void PlaybackController::stop() {
    assembly_track_peaks_.clear();
    assembly_loudness_.clear();
    assembly_audition_gains_ = {1.0F, 1.0F};
    position_timer_.stop();
    if (sink_ != nullptr) {
        sink_->suspend();
    }
    if (current_session_ != nullptr) {
        current_session_->stop();
    }
    assembly_switch_timer_.stop();
    assembly_transition_.reset();
    deferred_switch_seek_.reset();
    publishSession(nullptr);
    ended_ = false;
    momentary_lufs_ = -70.0;
    output_peak_db_ = -70.0;
    gain_reduction_db_ = 0.0;
    limiter_reduction_db_ = 0.0;
    emit stateChanged();
    emit meterChanged();
}

void PlaybackController::seek(qint64 millis) {
    if (!current_session_ || millis < 0)
        return;
    const auto target = static_cast<std::uint64_t>(millis);
    if (!assembly_loudness_.isEmpty()) {
        assembly_loudness_.clear();
        emit meterChanged();
    }
    if (const auto transition = assembly_transition_) {
        deferred_switch_seek_ = target;
        transition->cancelForSeek();
        checkAssemblySwitch();
        if (assembly_transition_ == transition)
            emit positionChanged();
        return;
    }
    requestPlaybackCue(*current_session_, target);
    if (isPlaying() && dynamic_cast<echo::audio::PlaybackSession*>(current_session_.get()))
        startPositionUpdates();
    emit positionChanged();
}

void PlaybackController::armFirstDeviceReadTiming(qint64 expectedFrame) {
    if (expectedFrame >= 0 || !current_session_ || isPaused()) {
        expected_device_read_frame_.store(expectedFrame, std::memory_order_relaxed);
        first_device_read_start_frame_.store(-1, std::memory_order_relaxed);
        first_device_read_wall_millis_.store(
            -QDateTime::currentMSecsSinceEpoch(),
            std::memory_order_release
        );
    }
}

qint64 PlaybackController::firstDeviceReadWallMillis() const {
    return std::max<qint64>(0, first_device_read_wall_millis_.load(std::memory_order_acquire));
}

qint64 PlaybackController::firstDeviceReadStartFrame() const {
    return first_device_read_start_frame_.load(std::memory_order_relaxed);
}

void PlaybackController::armAuditionContinuityCheck(qint64 expectedFrame, bool captureDevicePeak) {
    audition_missing_frames_.store(0, std::memory_order_relaxed);
    audition_first_missing_frame_.store(-1, std::memory_order_relaxed);
    audition_last_missing_frame_.store(-1, std::memory_order_relaxed);
    audition_first_missing_micros_.store(-1, std::memory_order_relaxed);
    audition_last_missing_micros_.store(-1, std::memory_order_relaxed);
    audition_expected_frame_.store(expectedFrame, std::memory_order_relaxed);
    audition_first_buffer_.store(-1, std::memory_order_relaxed);
    audition_first_read_frames_.store(0, std::memory_order_relaxed);
    audition_waiting_frames_.store(0, std::memory_order_relaxed);
    audition_last_callback_micros_.store(0, std::memory_order_relaxed);
    audition_max_callback_gap_micros_.store(0, std::memory_order_relaxed);
    audition_first_assembly_frame_.store(-1, std::memory_order_relaxed);
    audition_assembly_end_frame_.store(-1, std::memory_order_relaxed);
    audition_assembly_frame_delta_.store(0, std::memory_order_relaxed);
    audition_max_frame_delta_ = 0;
    audition_switches_ = 0;
    audition_device_peak_.store(-1.0F, std::memory_order_relaxed);
    capture_audition_device_peak_.store(captureDevicePeak, std::memory_order_relaxed);
    check_audition_continuity_.store(true, std::memory_order_release);
}

qreal PlaybackController::auditionDevicePeak() const {
    return audition_device_peak_.load(std::memory_order_relaxed);
}

QVariantMap PlaybackController::finishAuditionContinuityCheck() {
    check_audition_continuity_.store(false, std::memory_order_relaxed);
    return {
        {QStringLiteral("missing_frames"),
         audition_missing_frames_.load(std::memory_order_relaxed)},
        {QStringLiteral("first_missing_frame"),
         audition_first_missing_frame_.load(std::memory_order_relaxed)},
        {QStringLiteral("last_missing_frame"),
         audition_last_missing_frame_.load(std::memory_order_relaxed)},
        {QStringLiteral("first_missing_micros"),
         audition_first_missing_micros_.load(std::memory_order_relaxed)},
        {QStringLiteral("last_missing_micros"),
         audition_last_missing_micros_.load(std::memory_order_relaxed)},
        {QStringLiteral("waiting_frames"),
         audition_waiting_frames_.load(std::memory_order_relaxed)},
        {QStringLiteral("first_buffered_frames"),
         audition_first_buffer_.load(std::memory_order_relaxed)},
        {QStringLiteral("first_read_frames"),
         audition_first_read_frames_.load(std::memory_order_relaxed)},
        {QStringLiteral("max_callback_gap_micros"),
         audition_max_callback_gap_micros_.load(std::memory_order_relaxed)},
        {QStringLiteral("first_assembly_frame"),
         audition_first_assembly_frame_.load(std::memory_order_relaxed)},
        {QStringLiteral("assembly_end_frame"),
         audition_assembly_end_frame_.load(std::memory_order_relaxed)},
        {QStringLiteral("max_frame_delta"),
         std::max(
             audition_max_frame_delta_,
             audition_assembly_frame_delta_.load(std::memory_order_relaxed)
         )},
        {QStringLiteral("switches"), audition_switches_},
    };
}

bool PlaybackController::isPlaying() const {
    return current_session_ != nullptr && !current_session_->is_paused() && !ended_;
}

bool PlaybackController::isPaused() const {
    return current_session_ != nullptr && current_session_->is_paused();
}

bool PlaybackController::isActive() const {
    return current_session_ != nullptr && !ended_;
}

bool PlaybackController::isBuffering() const {
    return isPlaying()
           && (deferred_switch_seek_.has_value()
               || (current_session_->buffered_frames() == 0 && !current_session_->is_ended()));
}

qint64 PlaybackController::position() const {
    if (!current_session_)
        return 0;
    if (deferred_switch_seek_)
        return static_cast<qint64>(
            std::min(*deferred_switch_seek_, current_session_->duration_millis())
        );
    if (assembly_transition_)
        return static_cast<qint64>(assembly_transition_->active()->handoff_start_millis());
    if (const auto* assembly =
            dynamic_cast<const echo::audio::AssemblyPlaybackSession*>(current_session_.get()))
        return static_cast<qint64>(assembly->handoff_start_millis());
    return static_cast<qint64>(current_session_->position_millis());
}

qint64 PlaybackController::duration() const {
    const auto session = current_session_;
    return session != nullptr ? static_cast<qint64>(session->duration_millis()) : 0;
}

qreal PlaybackController::volume() const {
    return volume_;
}

qreal PlaybackController::momentaryLufs() const {
    return momentary_lufs_;
}

qreal PlaybackController::outputPeakDb() const {
    return output_peak_db_;
}

qreal PlaybackController::gainReductionDb() const {
    return gain_reduction_db_;
}

qreal PlaybackController::limiterReductionDb() const {
    return limiter_reduction_db_;
}

void PlaybackController::setVolume(qreal volume) {
    const qreal clamped = std::clamp(volume, 0.0, 1.0);
    if (qFuzzyCompare(clamped, volume_)) {
        return;
    }
    volume_ = clamped;
    if (sink_ != nullptr) {
        sink_->setVolume(volume_);
    }
    emit volumeChanged();
}

void PlaybackController::startPositionUpdates() {
    const bool waitingForSource =
        dynamic_cast<echo::audio::PlaybackSession*>(current_session_.get()) && isBuffering();
    position_timer_.start(waitingForSource ? kSourceBufferingUpdateMillis : kPositionUpdateMillis);
}

void PlaybackController::pumpPosition() {
    const auto session = current_session_;
    if (session && !session->error().empty()) {
        qWarning("audio playback failed: %s", session->error().c_str());
        error_text_ = std::dynamic_pointer_cast<echo::audio::AssemblyPlaybackSession>(session)
                          ? tr("Could not play the mix. Check that its sources are available.")
                          : tr("Could not play this audio. Check that its source is available.");
        stop();
        return;
    }
    if (position_timer_.interval() == kSourceBufferingUpdateMillis) {
        // Release the paused reference picture as soon as audio is ready.
        // The ordinary playhead and meter cadence resumes after this wait.
        if (isBuffering() && !session->is_stopped())
            return;
        position_timer_.setInterval(kPositionUpdateMillis);
    }
    if (session != nullptr) {
        QVariantList track_peaks;
        QVariantMap program;
        const auto* assembly = meteredAssembly();
        if (assembly) {
            const auto peaks = assembly->track_peaks();
            for (std::size_t i = 0; i < assembly->track_count(); ++i)
                track_peaks.push_back(
                    QVariantMap{
                        {QStringLiteral("left"), peaks[i].left_dbfs},
                        {QStringLiteral("right"), peaks[i].right_dbfs}
                    }
                );
            if (assembly_loudness_target_ != echo::audio::kAssemblyLoudnessOff) {
                if (const auto reading = assembly->program_loudness()) {
                    program = {
                        {QStringLiteral("measuredFrames"),
                         static_cast<qulonglong>(reading->measured_frames)},
                        {QStringLiteral("integratedLufs"), reading->integrated_lufs},
                        {QStringLiteral("truePeakDbtp"), reading->true_peak_dbtp}
                    };
                    if (reading->short_term_lufs)
                        program.insert(QStringLiteral("shortTermLufs"), *reading->short_term_lufs);
                }
            }
        }
        const auto snapshot = assembly ? assembly->meter_snapshot() : session->meter_snapshot();
        const bool changed =
            std::abs(momentary_lufs_ - snapshot.momentary_lufs) > 0.05
            || std::abs(output_peak_db_ - snapshot.output_peak_dbfs) > 0.05
            || std::abs(gain_reduction_db_ - snapshot.gain_reduction_decibels) > 0.05
            || std::abs(limiter_reduction_db_ - snapshot.limiter_reduction_decibels) > 0.05
            || track_peaks != assembly_track_peaks_ || program != assembly_loudness_;
        if (changed) {
            assembly_track_peaks_ = std::move(track_peaks);
            assembly_loudness_ = std::move(program);
            momentary_lufs_ = snapshot.momentary_lufs;
            output_peak_db_ = snapshot.output_peak_dbfs;
            gain_reduction_db_ = snapshot.gain_reduction_decibels;
            limiter_reduction_db_ = snapshot.limiter_reduction_decibels;
            emit meterChanged();
        }
    }
    if (session != nullptr && !deferred_switch_seek_ && session->is_ended()
        && session->buffered_frames() == 0 && !ended_) {
        ended_ = true;
        position_timer_.stop();
        if (meteredAssembly() && assembly_loudness_target_ != echo::audio::kAssemblyLoudnessOff) {
            // Allow the producer to finish measuring the last callback after the device drains.
            QTimer::singleShot(20, this, [this, session] {
                if (current_session_ == session && ended_)
                    pumpPosition();
            });
        }
        // An entire short take can play before the first UI timer tick.
        emit positionChanged();
        emit stateChanged();
        return;
    }
    emit positionChanged();
}
