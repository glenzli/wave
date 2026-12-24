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

#include <array>

namespace {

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
            alignment_pending_ = false;
            alignNativeButtons();
        });
    }

    void alignNativeButtons() const {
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
        native_window.titleVisibility = NSWindowTitleHidden;
        // The expanded client view and the titled frame can have different origins.
        const QPointF center =
            toolbar_->mapToScene(QPointF(toolbar_->width() / 2, toolbar_->height() / 2));
        const NSRect bounds = qt_view.bounds;
        const NSPoint target = NSMakePoint(
            NSMinX(bounds) + center.x(),
            qt_view.isFlipped ? NSMinY(bounds) + center.y() : NSMaxY(bounds) - center.y()
        );

        constexpr std::array<NSWindowButton, 3> button_types = {
            NSWindowCloseButton,
            NSWindowMiniaturizeButton,
            NSWindowZoomButton,
        };
        for (const NSWindowButton button_type : button_types) {
            NSButton* const button = [native_window standardWindowButton:button_type];
            NSView* const container = button.superview;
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
