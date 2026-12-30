#include "video_reference_controller.hpp"

#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>

#include <QDebug>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QPointer>
#include <QTimer>
#include <QVideoFrame>
#include <algorithm>
#include <cmath>
#include <cstring>

namespace {
constexpr qint64 playbackSeekThresholdMs = 110;
constexpr qint64 restartIntervalMs = 250;

qint64 milliseconds(CMTime time) {
    const double seconds = CMTimeGetSeconds(time);
    return std::isfinite(seconds) ? std::max<qint64>(0, std::llround(seconds * 1000)) : -1;
}

CMTime mediaTime(qint64 position) {
    return CMTimeMake(position, 1000);
}

// Keep the two NV12 planes in their original range. The scene graph handles conversion and scaling.
QVideoFrame videoFrame(CVPixelBufferRef pixels) {
    if (CVPixelBufferGetPixelFormatType(pixels) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        || CVPixelBufferGetPlaneCount(pixels) != 2)
        return {};
    const QSize size(int(CVPixelBufferGetWidth(pixels)), int(CVPixelBufferGetHeight(pixels)));
    QVideoFrameFormat format(size, QVideoFrameFormat::Format_NV12);
    format.setColorRange(QVideoFrameFormat::ColorRange_Video);
    if (CFTypeRef matrix = CVBufferCopyAttachment(pixels, kCVImageBufferYCbCrMatrixKey, nullptr)) {
        if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2))
            format.setColorSpace(QVideoFrameFormat::ColorSpace_BT709);
        else if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4))
            format.setColorSpace(QVideoFrameFormat::ColorSpace_BT601);
        else if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_2020))
            format.setColorSpace(QVideoFrameFormat::ColorSpace_BT2020);
        CFRelease(matrix);
    }
    QVideoFrame frame(format);
    if (CVPixelBufferLockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
        return {};
    const bool mapped = frame.map(QVideoFrame::WriteOnly);
    if (mapped) {
        for (int plane = 0; plane < 2; ++plane) {
            const auto* source =
                static_cast<const uchar*>(CVPixelBufferGetBaseAddressOfPlane(pixels, plane));
            const auto sourceStride = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane);
            const auto height = CVPixelBufferGetHeightOfPlane(pixels, plane);
            auto* destination = frame.bits(plane);
            const auto destinationStride = frame.bytesPerLine(plane);
            const auto rowBytes = std::min(sourceStride, size_t(destinationStride));
            for (size_t row = 0; row < height; ++row)
                std::memcpy(
                    destination + row * destinationStride,
                    source + row * sourceStride,
                    rowBytes
                );
        }
        frame.unmap();
    }
    CVPixelBufferUnlockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly);
    return mapped ? frame : QVideoFrame{};
}
} // namespace

struct VideoReferenceController::State {
    QUrl source;
    QUrl editedVideoSource;
    QString editedMediaPath;
    QString error;
    QPointer<QVideoSink> sink;
    QTimer loadTimer;
    QTimer frameTimer;
    QElapsedTimer lastSeek;
    QElapsedTimer lastPositionUpdate;
    QElapsedTimer previewProfileClock;
    AVPlayer* player = nil;
    AVPlayerItemVideoOutput* output = nil;
    AVURLAsset* editedMediaProbe = nil;
    qint64 position = 0;
    qint64 duration = 0;
    qint64 presentedSeek = -1;
    qint64 pendingFrameSeek = -1;
    int rotation = 0;
    bool mirrored = false;
    quint64 session = 0;
    quint64 positionIntent = 0;
    quint64 probeRequest = 0;
    bool playing = false;
    bool mediaReady = false;
    bool seeking = false;
    bool needsSeek = true;
};

VideoReferenceController::VideoReferenceController(QObject* parent) :
    QObject(parent), state_(std::make_unique<State>()) {
    state_->loadTimer.setInterval(40);
    connect(&state_->loadTimer, &QTimer::timeout, this, &VideoReferenceController::waitForMedia);
    state_->frameTimer.setInterval(10);
    state_->frameTimer.setTimerType(Qt::PreciseTimer);
    connect(&state_->frameTimer, &QTimer::timeout, this, &VideoReferenceController::presentFrame);
    if (qEnvironmentVariable("WAVE_DEBUG_ASSISTANT_CASE")
        == QStringLiteral("video-reference-performance"))
        state_->previewProfileClock.start();
}

VideoReferenceController::~VideoReferenceController() {
    [state_->editedMediaProbe cancelLoading];
    close();
}

QUrl VideoReferenceController::source() const {
    return state_->source;
}

QUrl VideoReferenceController::editedVideoSource() const {
    return state_->editedVideoSource;
}

QString VideoReferenceController::fileName() const {
    return state_->source.fileName();
}

QString VideoReferenceController::errorText() const {
    return state_->error;
}

bool VideoReferenceController::ready() const {
    return state_->mediaReady && state_->presentedSeek >= 0;
}

void VideoReferenceController::setSource(const QUrl& source) {
    if (state_->source == source && state_->error.isEmpty())
        return;
    state_->source = source;
    open();
}

void VideoReferenceController::probeEditedMedia(const QString& path) {
    if (state_->editedMediaPath == path)
        return;
    state_->editedMediaPath = path;
    const auto request = ++state_->probeRequest;
    [state_->editedMediaProbe cancelLoading];
    state_->editedMediaProbe = nil;
    if (!state_->editedVideoSource.isEmpty()) {
        state_->editedVideoSource.clear();
        emit editedVideoSourceChanged();
    }
    if (path.isEmpty())
        return;

    const auto source = QUrl::fromLocalFile(path);
    NSURL* const file = [NSURL fileURLWithPath:path.toNSString()];
    state_->editedMediaProbe = [AVURLAsset URLAssetWithURL:file options:nil];
    const QPointer<VideoReferenceController> owner(this);
    [state_->editedMediaProbe
        loadTracksWithMediaType:AVMediaTypeVideo
              completionHandler:^(NSArray<AVAssetTrack*>* tracks, NSError* error) {
                const bool containsPicture = !error && tracks.count > 0;
                dispatch_async(dispatch_get_main_queue(), ^{
                  if (!owner || owner->state_->probeRequest != request)
                      return;
                  owner->state_->editedMediaProbe = nil;
                  if (!containsPicture)
                      return;
                  owner->state_->editedVideoSource = source;
                  emit owner->editedVideoSourceChanged();
                });
              }];
}

void VideoReferenceController::setVideoSink(QVideoSink* sink) {
    if (state_->sink == sink)
        return;
    if (state_->sink)
        state_->sink->setVideoFrame({});
    state_->sink = sink;
    open();
}

void VideoReferenceController::open() {
    const auto& profile = state_->previewProfileClock;
    close();
    state_->error.clear();
    if (!state_->sink || state_->source.isEmpty()) {
        emit stateChanged();
        return;
    }
    if (!state_->source.isLocalFile() || !QFileInfo(state_->source.toLocalFile()).isFile()) {
        fail(unavailableFile);
        return;
    }

    const auto started = profile.isValid() ? profile.nsecsElapsed() : 0;
    NSURL* const file = [NSURL fileURLWithPath:state_->source.toLocalFile().toNSString()];
    AVPlayerItem* const item = [AVPlayerItem playerItemWithURL:file];
    state_->output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{
        (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
    }];
    [item addOutput:state_->output];
    state_->player = [AVPlayer playerWithPlayerItem:item];
    state_->player.muted = YES;
    state_->player.volume = 0;

    state_->loadTimer.start();
    if (profile.isValid())
        qInfo(
            "WAVE_PICTURE open %lld %lld",
            started / 1000,
            (profile.nsecsElapsed() - started) / 1000
        );
    emit stateChanged();
}

void VideoReferenceController::close() {
    ++state_->session;
    state_->loadTimer.stop();
    state_->frameTimer.stop();
    [state_->player pause];
    [state_->player.currentItem cancelPendingSeeks];
    state_->player = nil;
    state_->output = nil;
    if (state_->sink)
        state_->sink->setVideoFrame({});
    state_->mediaReady = false;
    state_->seeking = false;
    state_->needsSeek = true;
    state_->presentedSeek = -1;
    state_->pendingFrameSeek = -1;
    state_->duration = 0;
    state_->lastSeek.invalidate();
    state_->lastPositionUpdate.invalidate();
}

void VideoReferenceController::fail(const char* message) {
    close();
    state_->error = tr(message);
    emit stateChanged();
}

void VideoReferenceController::waitForMedia() {
    AVPlayerItem* const item = state_->player.currentItem;
    if (item.status == AVPlayerItemStatusFailed) {
        fail(openFailed);
        return;
    }
    if (item.status != AVPlayerItemStatusReadyToPlay)
        return;
    state_->loadTimer.stop();
    bool containsVideo = false;
    for (AVPlayerItemTrack* track in item.tracks) {
        if (!containsVideo && [track.assetTrack.mediaType isEqualToString:AVMediaTypeVideo]) {
            containsVideo = true;
            const auto transform = track.assetTrack.preferredTransform;
            state_->mirrored = transform.a * transform.d - transform.b * transform.c < 0;
            const double angle =
                std::atan2(transform.b, state_->mirrored ? -transform.a : transform.a);
            state_->rotation = (360 + 90 * int(std::round(angle / std::atan2(1.0, 0.0)))) % 360;
        }
        if ([track.assetTrack.mediaType isEqualToString:AVMediaTypeAudio])
            track.enabled = NO;
    }
    state_->duration = milliseconds(item.duration);
    if (!containsVideo || state_->duration <= 0) {
        fail(missingPicture);
        return;
    }
    state_->mediaReady = true;
    if (state_->previewProfileClock.isValid())
        qInfo("WAVE_PICTURE ready %lld", state_->previewProfileClock.nsecsElapsed() / 1000);
    synchronize();
}

void VideoReferenceController::follow(qint64 position, bool playing) {
    position = std::max<qint64>(0, position);
    const qint64 delta = position - state_->position;
    const qint64 elapsed =
        state_->lastPositionUpdate.isValid() ? state_->lastPositionUpdate.elapsed() : 0;
    state_->lastPositionUpdate.start();
    // Both clocks advance while the UI is busy. Only movement beyond that
    // elapsed time signals a forward jump in the audio transport.
    if (playing != state_->playing || delta < -24 || delta > elapsed + playbackSeekThresholdMs
        || (!playing && delta != 0)) {
        ++state_->positionIntent;
        state_->needsSeek = true;
    }
    state_->position = position;
    state_->playing = playing;
    synchronize();
}

void VideoReferenceController::synchronize() {
    if (!state_->mediaReady)
        return;
    const qint64 target = std::clamp<qint64>(state_->position, 0, state_->duration - 1);
    const bool shouldPlay = state_->playing && state_->position < state_->duration;
    if (!shouldPlay && state_->player.rate != 0)
        [state_->player pause];
    if (state_->seeking)
        return;

    const qint64 current = milliseconds(state_->player.currentTime);
    if (state_->needsSeek || (!shouldPlay && std::abs(current - target) > 2)) {
        seek(target);
    } else if (
        shouldPlay && std::abs(current - target) > playbackSeekThresholdMs
        && state_->lastSeek.hasExpired(restartIntervalMs)
    ) {
        seek(target);
    } else if (shouldPlay && state_->player.rate == 0) {
        [state_->player playImmediatelyAtRate:1];
        if (!state_->frameTimer.isActive())
            state_->frameTimer.start();
    }
}

void VideoReferenceController::seek(qint64 target) {
    state_->needsSeek = false;
    state_->seeking = true;
    state_->pendingFrameSeek = -1;
    state_->frameTimer.stop();
    [state_->player pause];
    const QPointer<VideoReferenceController> owner(this);
    const auto session = state_->session;
    const auto intent = state_->positionIntent;
    const auto& profile = state_->previewProfileClock;
    const auto started = profile.isValid() ? profile.nsecsElapsed() : 0;
    if (profile.isValid())
        qInfo("WAVE_PICTURE seek %lld %lld %d", started / 1000, target, state_->playing);
    [state_->player seekToTime:mediaTime(target)
               toleranceBefore:kCMTimeZero
                toleranceAfter:kCMTimeZero
             completionHandler:^(BOOL finished) {
               dispatch_async(dispatch_get_main_queue(), ^{
                 if (!owner || owner->state_->session != session)
                     return;
                 auto& state = *owner->state_;
                 state.seeking = false;
                 if (state.previewProfileClock.isValid())
                     qInfo(
                         "WAVE_PICTURE sought %lld %lld %d",
                         state.previewProfileClock.nsecsElapsed() / 1000,
                         target,
                         finished && state.positionIntent == intent
                     );
                 if (state.positionIntent != intent) {
                     owner->synchronize();
                     return;
                 }
                 if (!finished) {
                     owner->fail(seekFailed);
                     return;
                 }
                 state.pendingFrameSeek = target;
                 state.lastSeek.start();
                 state.frameTimer.start();
                 owner->presentFrame();
                 if (state.playing && state.position < state.duration)
                     [state.player playImmediatelyAtRate:1];
               });
             }];
}

void VideoReferenceController::presentFrame() {
    const auto& profile = state_->previewProfileClock;
    const auto started = profile.isValid() ? profile.nsecsElapsed() : 0;
    if (!state_->sink) {
        close();
        return;
    }
    if (state_->player.currentItem.status == AVPlayerItemStatusFailed) {
        fail(openFailed);
        return;
    }
    const CMTime position = state_->player.currentTime;
    const bool shouldPlay = state_->playing && state_->position < state_->duration;
    if (state_->pendingFrameSeek < 0 && ![state_->output hasNewPixelBufferForItemTime:position]) {
        if (!shouldPlay)
            state_->frameTimer.stop();
        return;
    }
    CMTime display = kCMTimeInvalid;
    CVPixelBufferRef pixels = [state_->output copyPixelBufferForItemTime:position
                                                      itemTimeForDisplay:&display];
    if (!pixels)
        return;
    const auto decoded = profile.isValid() ? profile.nsecsElapsed() : 0;
    auto frame = videoFrame(pixels);
    CVPixelBufferRelease(pixels);
    if (!frame.isValid()) {
        fail(openFailed);
        return;
    }
    if (CMTIME_IS_NUMERIC(display))
        frame.setStartTime(
            CMTimeConvertScale(display, 1000000, kCMTimeRoundingMethod_Default).value
        );
#if QT_VERSION >= QT_VERSION_CHECK(6, 7, 0)
    frame.setRotation(static_cast<QtVideo::Rotation>(state_->rotation));
#else
    frame.setRotationAngle(static_cast<QVideoFrame::RotationAngle>(state_->rotation));
#endif
    frame.setMirrored(state_->mirrored);
    const bool firstFrame = !ready();
    if (state_->pendingFrameSeek >= 0) {
        state_->presentedSeek = state_->pendingFrameSeek;
        state_->pendingFrameSeek = -1;
    }
    state_->sink->setVideoFrame(frame);
    if (profile.isValid())
        qInfo(
            "WAVE_PICTURE frame %lld %lld %lld %lld",
            started / 1000,
            milliseconds(display),
            (decoded - started) / 1000,
            (profile.nsecsElapsed() - decoded) / 1000
        );
    if (!shouldPlay)
        state_->frameTimer.stop();
    if (firstFrame)
        emit stateChanged();
}

QVariantMap VideoReferenceController::inspectDecodedFrame() const {
    if (!state_->sink || !ready())
        return {};
    const auto frame = state_->sink->videoFrame();
    return {
        {QStringLiteral("position"), milliseconds(state_->player.currentTime)},
        {QStringLiteral("frame"),
         frame.startTime() < 0 ? -1 : std::llround(frame.startTime() / 1000.0)},
        {QStringLiteral("width"), frame.width()},
        {QStringLiteral("seek"), state_->presentedSeek},
        {QStringLiteral("seeking"), state_->seeking},
        {QStringLiteral("playing"), state_->player.rate != 0},
        {QStringLiteral("muted"), state_->player.isMuted && state_->player.volume == 0},
        {QStringLiteral("displayed"), frame.isValid()},
        {QStringLiteral("framePolling"), state_->frameTimer.isActive()},
    };
}
