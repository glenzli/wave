//! Compact post-fader stereo peak display. Values are producer-side dBFS.
import QtQuick

Item {
    id: meter
    property real leftDb: -70
    property real rightDb: -70
    readonly property real peakDb: Math.max(leftDb, rightDb)
    implicitWidth: 108
    implicitHeight: 18
    Accessible.role: Accessible.Indicator
    Accessible.name: qsTr("Track level")
    Accessible.description: peakDb > -60 ? peakDb.toFixed(1) + " dBFS" : qsTr("Silent")

    Column {
        anchors.left: parent.left
        anchors.right: reading.left
        anchors.rightMargin: Theme.spaceXs
        anchors.verticalCenter: parent.verticalCenter
        spacing: 3
        Repeater {
            model: 2
            Rectangle {
                required property int index
                readonly property real sampleDb: index === 0 ? meter.leftDb : meter.rightDb
                width: parent.width
                height: 5
                radius: 2
                color: Theme.panelInset
                border.color: Theme.border
                Rectangle {
                    x: 1
                    y: 1
                    width: Math.max(0, parent.width - 2) * Math.max(0, Math.min(1, (parent.sampleDb + 60) / 60))
                    height: parent.height - 2
                    radius: 1.5
                    color: parent.sampleDb >= 0 ? Theme.likeAccent : parent.sampleDb > -6 ? Theme.ratingAccent : Theme.accent
                }
                Rectangle {
                    x: parent.width * 0.9
                    width: 1
                    height: parent.height - 2
                    y: 1
                    color: Theme.panelRaised
                }
            }
        }
    }
    Text {
        id: reading
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: 27
        text: meter.peakDb > -60 ? meter.peakDb.toFixed(0) : "−∞"
        font.family: "Menlo"
        font.pixelSize: Theme.fontMeta
        horizontalAlignment: Text.AlignRight
        color: meter.peakDb >= 0 ? Theme.likeAccent : Theme.textSecondary
    }
    HoverHandler { id: hover }
    EchoToolTip {
        hovered: hover.hovered
        text: qsTr("Stereo peak after track gain, before master processing. Preview buffering may lead audible output.")
    }
}
