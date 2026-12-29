//! Shared native titlebar geometry, safe areas, surface and window movement.
import QtQuick
import QtQuick.Controls
import QtQuick.Window

ToolBar {
    id: chrome
    required property var hostWindow
    property color surfaceColor: Theme.chrome
    objectName: "titleToolBar"
    implicitHeight: Theme.titleBarHeight
    topPadding: 0
    bottomPadding: 0
    leftPadding: Math.max(SafeArea.margins.left,
        Qt.platform.os === "osx" && hostWindow.visibility !== Window.FullScreen ? 88 : 16)
    rightPadding: Math.max(SafeArea.margins.right, Qt.platform.os === "windows" ? 152 : 16)
    readonly property real windowCenterOffset: (rightPadding - leftPadding) / 2
    background: Rectangle {
        color: chrome.surfaceColor
        DragHandler {
            target: null
            acceptedButtons: Qt.LeftButton
            onActiveChanged: if (active) chrome.hostWindow.startSystemMove()
        }
    }
}
