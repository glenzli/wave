//! Document identity, editor selection and actions inside the shared window chrome.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

EchoWindowChrome {
    id: titleBar
    required property string projectName
    required property bool dirty
    required property bool processing
    required property bool hasSource
    required property bool hasProject
    required property bool multitrack
    property bool canUndo: false
    property bool canRedo: false
    property bool canSave: !processing
    property string projectStatus: ""
    signal waveformRequested()
    signal multitrackRequested()
    signal openProjectRequested()
    signal closeProjectRequested()
    signal saveRequested()
    signal exportRequested()
    signal undoRequested()
    signal redoRequested()
    signal settingsRequested()
    signal assistantRequested()
    property bool assistantVisible: false
    Accessible.name: qsTr("Wave · Audio editing")

    contentItem: Item {
        RowLayout {
            id: identity
            objectName: "projectIdentity"
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(0, Math.min(310, modes.x - 16))
            spacing: 8
            Text {
                text: "WAVE"
                color: Theme.textPrimary
                font.pixelSize: 13
                font.weight: Font.Bold
                font.letterSpacing: 1.6
                Layout.alignment: Qt.AlignVCenter
            }
            Rectangle { Layout.preferredWidth: 1; Layout.preferredHeight: 14; color: Theme.border }
            Text {
                objectName: "projectTitle"
                Layout.fillWidth: true
                Layout.maximumWidth: implicitWidth
                text: titleBar.projectName
                textFormat: Text.PlainText
                color: Theme.textPrimary
                font.pixelSize: Theme.fontBody
                font.weight: Font.Medium
                elide: Text.ElideMiddle
                maximumLineCount: 1
                HoverHandler { id: titleHover }
                EchoToolTip {
                    hovered: titleHover.hovered
                    text: titleBar.projectStatus || titleBar.projectName
                }
            }
            Rectangle {
                objectName: "projectDirtyMarker"
                visible: titleBar.dirty
                Layout.preferredWidth: 6; Layout.preferredHeight: 6
                radius: 3; color: Theme.warningText
                Accessible.name: qsTr("Unsaved changes")
            }
            Item { Layout.fillWidth: true }
        }
        Rectangle {
            id: modes
            objectName: "editorModes"
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.horizontalCenterOffset: titleBar.windowCenterOffset
            anchors.verticalCenter: parent.verticalCenter
            width: modeButtons.implicitWidth + 6
            height: Theme.compactControlHeight + 4
            radius: Theme.controlRadius
            color: Theme.panelInset
            border.color: Theme.border
            enabled: titleBar.hasSource && !titleBar.processing
            Row {
                id: modeButtons
                anchors.centerIn: parent
                spacing: 2

                EchoWorkspaceTab {
                    objectName: "waveformModeButton"
                    source: "qrc:/EchoDesktop/icons/waveform.svg"
                    text: qsTr("Waveform")
                    toolTipText: qsTr("Waveform / Spectrum")
                    selected: !titleBar.multitrack
                    onClicked: titleBar.waveformRequested()
                }
                EchoWorkspaceTab {
                    objectName: "multitrackModeButton"
                    source: "qrc:/EchoDesktop/icons/assembly.svg"
                    text: qsTr("Multitrack")
                    toolTipText: text
                    selected: titleBar.multitrack
                    onClicked: titleBar.multitrackRequested()
                }
            }
        }
        RowLayout {
            id: actions
            objectName: "projectActions"
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4
            EchoIconButton {
                objectName: "undoProjectButton"
                source: "qrc:/EchoDesktop/icons/undo.svg"
                toolTipText: qsTr("Undo")
                enabled: titleBar.canUndo && !titleBar.processing
                onClicked: titleBar.undoRequested()
            }
            EchoIconButton {
                objectName: "redoProjectButton"
                source: "qrc:/EchoDesktop/icons/redo.svg"
                toolTipText: qsTr("Redo")
                enabled: titleBar.canRedo && !titleBar.processing
                onClicked: titleBar.redoRequested()
            }
            Rectangle { Layout.preferredWidth: 1; Layout.preferredHeight: 14; color: Theme.border }
            EchoIconButton {
                objectName: "openProjectButton"
                source: "qrc:/EchoDesktop/icons/folder.svg"
                toolTipText: qsTr("Open project…")
                enabled: !titleBar.processing
                onClicked: titleBar.openProjectRequested()
            }
            EchoIconButton {
                objectName: "saveProjectButton"
                source: "qrc:/EchoDesktop/icons/save.svg"
                toolTipText: qsTr("Save project")
                enabled: titleBar.canSave
                onClicked: titleBar.saveRequested()
            }
            EchoIconButton {
                objectName: "closeProjectButton"
                source: "qrc:/EchoDesktop/icons/circle-x.svg"
                toolTipText: qsTr("Close project")
                icon.color: enabled ? Theme.destructiveText : Theme.textDisabled
                hoverSurfaceColor: Qt.alpha(Theme.destructiveText, 0.10)
                visible: titleBar.hasProject
                enabled: !titleBar.processing
                onClicked: titleBar.closeProjectRequested()
            }
            EchoIconButton {
                objectName: "exportAudioButton"
                source: "qrc:/EchoDesktop/icons/export.svg"
                toolTipText: qsTr("Export mix…")
                visible: titleBar.multitrack
                enabled: titleBar.hasSource && !titleBar.processing
                onClicked: titleBar.exportRequested()
            }
            Rectangle { Layout.preferredWidth: 1; Layout.preferredHeight: 14; color: Theme.border }
            EchoIconButton {
                objectName: "waveAssistantButton"
                source: "qrc:/EchoDesktop/icons/sparkles.svg"
                toolTipText: qsTr("AI editing")
                selected: titleBar.assistantVisible
                onClicked: titleBar.assistantRequested()
            }
            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/tune.svg"
                toolTipText: qsTr("Settings")
                onClicked: titleBar.settingsRequested()
            }
        }
    }
}
