//! Aligns AppKit's traffic lights with the QML title toolbar in the client area.

#import <AppKit/AppKit.h>

#include "mac_titlebar.hpp"

#include <QEvent>
#include <QGuiApplication>
#include <QObject>
#include <QPointer>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTimer>

#include <algorithm>
#include <array>

namespace {

constexpr std::array<NSWindowButton, 3> button_types{
    NSWindowCloseButton,
    NSWindowMiniaturizeButton,
    NSWindowZoomButton,
};

class MacTitleBarAlignment final : public QObject {
  public:
    MacTitleBarAlignment(QQuickWindow* window, QQuickItem* toolbar) :
        QObject(window), window_(window), toolbar_(toolbar) {
        window_->installEventFilter(this);
        connect(window_, &QWindow::screenChanged, this, [this] { scheduleAlignment(); });
        connect(window_, &QWindow::activeChanged, this, [this] { scheduleAlignment(); });
        connect(toolbar_, &QQuickItem::heightChanged, this, [this] { scheduleAlignment(); });
        connect(toolbar_, &QQuickItem::yChanged, this, [this] { scheduleAlignment(); });
        scheduleAlignment();
    }

    ~MacTitleBarAlignment() override {
        removeFrameObservers();
    }

  protected:
    bool eventFilter(QObject* watched, QEvent* event) override {
        if (watched == window_) {
            switch (event->type()) {
            case QEvent::Show:
            case QEvent::Expose:
            case QEvent::Resize:
            case QEvent::WindowStateChange:
                scheduleAlignment();
                break;
            default:
                break;
            }
        }
        return QObject::eventFilter(watched, event);
    }

  private:
    void scheduleAlignment() {
        if (alignment_pending_) {
            return;
        }
        alignment_pending_ = true;
        QTimer::singleShot(0, this, [this] {
            alignNativeButtons();
            alignment_pending_ = false;
        });
    }

    using NativeFrames = std::array<NSView*, button_types.size() * 2>;

    void removeFrameObservers() {
        NSNotificationCenter* const center = NSNotificationCenter.defaultCenter;
        for (id& observer : frame_observers_) {
            if (observer != nil) {
                [center removeObserver:observer];
                observer = nil;
            }
        }
    }

    void observeNativeFrames(const NativeFrames& frames) {
        if (frames == observed_frames_) {
            return;
        }
        removeFrameObservers();
        observed_frames_ = frames;
        NSNotificationCenter* const center = NSNotificationCenter.defaultCenter;
        for (size_t index = 0; index < frames.size(); ++index) {
            NSView* const view = frames[index];
            const auto first = frames.begin() + index;
            if (view == nil || std::find(frames.begin(), first, view) != first) {
                continue;
            }
            view.postsFrameChangedNotifications = YES;
            frame_observers_[index] =
                [center addObserverForName:NSViewFrameDidChangeNotification
                                    object:view
                                     queue:nil
                                usingBlock:^(NSNotification*) { scheduleAlignment(); }];
        }
    }

    void alignNativeButtons() {
        if (!window_ || !window_->isVisible() || !window_->handle()
            || window_->visibility() == QWindow::FullScreen || !toolbar_
            || toolbar_->height() <= 0) {
            return;
        }
        NSView* const qt_view = reinterpret_cast<NSView*>(window_->winId());
        NSWindow* const native_window = qt_view.window;
        if (native_window == nil) {
            return;
        }
        if (native_window.titleVisibility != NSWindowTitleHidden) {
            native_window.titleVisibility = NSWindowTitleHidden;
        }
        NativeFrames frames{};
        for (size_t index = 0; index < button_types.size(); ++index) {
            NSButton* const button = [native_window standardWindowButton:button_types[index]];
            frames[index] = button;
            frames[index + button_types.size()] = button.superview;
        }
        // AppKit can lay out the frame again after the Qt window has settled.
        observeNativeFrames(frames);
        // The expanded client view and the titled frame can have different origins.
        const QPointF center =
            toolbar_->mapToScene(QPointF(toolbar_->width() / 2, toolbar_->height() / 2));
        const NSRect bounds = qt_view.bounds;
        const NSPoint target = NSMakePoint(
            NSMinX(bounds) + center.x(),
            qt_view.isFlipped ? NSMinY(bounds) + center.y() : NSMaxY(bounds) - center.y()
        );

        for (size_t index = 0; index < button_types.size(); ++index) {
            NSView* const button = frames[index];
            NSView* const container = frames[index + button_types.size()];
            if (container == nil) {
                continue;
            }
            const NSPoint target_in_container = [container convertPoint:target fromView:qt_view];
            NSRect frame = button.frame;
            if (!qFuzzyCompare(NSMidY(frame), target_in_container.y)) {
                frame.origin.y = target_in_container.y - NSHeight(frame) / 2.0;
                [button setFrameOrigin:frame.origin];
            }
        }
    }

    QPointer<QQuickWindow> window_;
    QPointer<QQuickItem> toolbar_;
    NativeFrames observed_frames_{};
    std::array<id, button_types.size() * 2> frame_observers_{};
    bool alignment_pending_ = false;
};

} // namespace

void installMacTitleBarAlignment(QQuickWindow* window, QQuickItem* toolbar) {
    if (window == nullptr || toolbar == nullptr
        || QGuiApplication::platformName() != QStringLiteral("cocoa")) {
        return;
    }
    new MacTitleBarAlignment(window, toolbar);
}
