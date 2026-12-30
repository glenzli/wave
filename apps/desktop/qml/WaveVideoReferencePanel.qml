import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia

Rectangle {
    id: picture
    required property var controller
    required property var readPosition
    required property real playheadMillis
    required property bool audioPlaying
    required property bool collapsed
    required property bool active
    readonly property int headerHeight: Theme.compactControlHeight + 8

    signal toggleRequested
    signal closeRequested

    objectName: "waveVideoReferencePanel"
    color: Theme.panelRaised
    implicitHeight: headerHeight + (collapsed ? 1 : Math.round(width * 9 / 16) + 1)
    Accessible.role: Accessible.Pane
    Accessible.name: qsTr("Video reference")

    function synchronize(): void {
        if (active)
            controller.follow(readPosition(), audioPlaying);
    }

    onActiveChanged: {
        synchronize();
        controller?.setVideoSink(active ? output.videoSink : null);
    }
    onPlayheadMillisChanged: synchronize()
    onAudioPlayingChanged: synchronize()

    Timer {
        interval: 20
        running: picture.active && picture.audioPlaying
        repeat: true
        onTriggered: picture.synchronize()
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: picture.headerHeight
            Layout.leftMargin: Theme.spaceSm
            Layout.rightMargin: 4
            spacing: 4

            EchoIcon { source: "qrc:/EchoDesktop/icons/filmstrip.svg"; size: 15; color: Theme.controlIconInk }
            Label {
                text: qsTr("Video reference")
                color: Theme.textPrimary
                font.pixelSize: Theme.fontBody
                font.weight: Font.DemiBold
            }
            Label {
                Layout.fillWidth: true
                Layout.leftMargin: 4
                text: picture.controller?.fileName ?? ""
                elide: Text.ElideMiddle
                color: Theme.textSecondary
                font.pixelSize: Theme.fontBody
            }
            EchoIconButton {
                objectName: "waveVideoReferenceToggle"
                source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                rotation: picture.collapsed ? 0 : 180
                accessibleName: picture.collapsed ? qsTr("Expand video reference") : qsTr("Collapse video reference")
                toolTipText: accessibleName
                onClicked: picture.toggleRequested()
            }
            EchoIconButton {
                objectName: "waveVideoReferenceClose"
                source: "qrc:/EchoDesktop/icons/circle-x.svg"
                accessibleName: qsTr("Close video reference")
                toolTipText: accessibleName
                onClicked: picture.closeRequested()
            }
        }

        Rectangle {
            visible: !picture.collapsed
            Layout.fillWidth: true
            Layout.fillHeight: true
            color: "#101010"

            VideoOutput {
                id: output
                anchors.fill: parent
                fillMode: VideoOutput.PreserveAspectFit
            }
            Label {
                anchors.centerIn: parent
                width: Math.max(0, parent.width - 32)
                visible: picture.active && !picture.controller?.ready
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: picture.controller?.errorText || qsTr("Loading reference video…")
                color: "#eeeeee"
            }
        }
        Rectangle { Layout.fillWidth: true; implicitHeight: 1; color: Theme.border }
    }
}
