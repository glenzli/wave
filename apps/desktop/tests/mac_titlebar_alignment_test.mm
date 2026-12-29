#import <AppKit/AppKit.h>

#include "mac_titlebar.hpp"

#include <QEvent>
#include <QEventLoop>
#include <QGuiApplication>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTimer>

#include <algorithm>
#include <array>
#include <cmath>
#include <iostream>

namespace {

constexpr std::array<NSWindowButton, 3> button_types{
    NSWindowCloseButton,
    NSWindowMiniaturizeButton,
    NSWindowZoomButton,
};

void settle() {
    QEventLoop loop;
    QTimer::singleShot(150, &loop, &QEventLoop::quit);
    loop.exec();
}

double maximumOffset(NSView* view, const QQuickItem& toolbar) {
    const double center = toolbar.mapToScene(QPointF(0, toolbar.height() / 2)).y();
    const double qml_y =
        [view convertPoint:NSMakePoint(0, view.isFlipped ? center : NSHeight(view.bounds) - center)
                    toView:nil]
            .y;
    double offset = 0;
    for (const auto type : button_types) {
        NSButton* const button = [view.window standardWindowButton:type];
        if (button.superview == nil) {
            return INFINITY;
        }
        const NSRect bounds = button.bounds;
        const double button_y =
            [button convertPoint:NSMakePoint(NSMidX(bounds), NSMidY(bounds)) toView:nil].y;
        offset = std::max(offset, std::abs(button_y - qml_y));
    }
    return offset;
}

bool checkAlignment(const char* phase, NSView* view, const QQuickItem& toolbar) {
    const double offset = maximumOffset(view, toolbar);
    std::cout << phase << " " << offset << " pt\n";
    return offset <= 0.5;
}

} // namespace

int main(int argc, char** argv) {
    QGuiApplication app(argc, argv);
    QQuickWindow window;
    window.setFlags(Qt::Window | Qt::ExpandedClientAreaHint | Qt::NoTitleBarBackgroundHint);
    window.resize(620, 400);
    QQuickItem toolbar(window.contentItem());
    toolbar.setSize(QSizeF(620, 48));
    installMacTitleBarAlignment(&window, &toolbar);
    window.show();
    settle();

    NSView* const view = reinterpret_cast<NSView*>(window.winId());
    if (!checkAlignment("shown", view, toolbar)) {
        return 1;
    }

    // AppKit can reset these frames without changing the Qt window or toolbar.
    for (const auto type : button_types) {
        NSButton* const button = [view.window standardWindowButton:type];
        NSPoint origin = button.frame.origin;
        origin.y += button.superview.isFlipped ? -8 : 8;
        [button setFrameOrigin:origin];
    }
    if (maximumOffset(view, toolbar) < 7.5) {
        std::cerr << "native button frame did not move\n";
        return 1;
    }
    // Drain the queued alignment before dispatching unrelated native window events.
    QCoreApplication::sendPostedEvents(nullptr, QEvent::MetaCall);
    if (!checkAlignment("after native layout", view, toolbar)) {
        return 1;
    }

    toolbar.setHeight(56);
    window.resize(700, 470);
    settle();
    if (!checkAlignment("after resize", view, toolbar)) {
        return 1;
    }

    toolbar.setHeight(48);
    window.hide();
    window.show();
    settle();
    return checkAlignment("shown again", view, toolbar) ? 0 : 1;
}
