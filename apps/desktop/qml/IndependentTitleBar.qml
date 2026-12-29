//! Document identity, editor selection and actions inside the shared window chrome.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

EchoWindowChrome {
    id: titleBar
    required property string projectName
    property string projectFileName: ""
    required property bool dirty
    required property bool processing
    property bool editingBusy: processing
    required property bool hasSource
    required property bool hasProject
    required property bool multitrack
    property bool welcomePage: false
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
            visible: !titleBar.welcomePage
            width: Math.max(0, modes.x - Theme.spaceLg)
            spacing: 8
            readonly property real titleRoom: Math.max(0, width - projectIcon.implicitWidth - spacing
                - (dirtyMarker.visible ? dirtyMarker.implicitWidth + spacing : 0))
            Rectangle {
                id: projectIcon
                implicitWidth: 24
                implicitHeight: 24
                radius: Theme.controlRadius
                color: Theme.surfaceSubtle
                EchoIcon {
                    anchors.centerIn: parent
                    size: 16
                    source: "qrc:/EchoDesktop/icons/waveform.svg"
                    color: Theme.textPrimary
                }
            }
            Text {
                id: projectTitleLabel
                objectName: "projectTitle"
                Layout.preferredWidth: Math.min(implicitWidth, identity.titleRoom)
                text: titleBar.projectName
                textFormat: Text.PlainText
                color: Theme.textPrimary
                font.pixelSize: Theme.fontTitle
                font.weight: Theme.documentTitleWeight
                renderType: Theme.controlTextRenderType
                elide: Text.ElideMiddle
                maximumLineCount: 1
                HoverHandler { id: titleHover }
                EchoToolTip {
                    hovered: titleHover.hovered
                    text: titleBar.projectStatus || titleBar.projectName
                }
            }
            Rectangle {
                id: dirtyMarker
                objectName: "projectDirtyMarker"
                visible: titleBar.dirty
                implicitWidth: 6; implicitHeight: 6
                radius: 3; color: Theme.warningText
                Accessible.name: qsTr("Unsaved changes")
            }
            Text {
                objectName: "projectFileLabel"
                visible: !!titleBar.projectFileName && titleBar.projectFileName !== titleBar.projectName
                    && projectTitleLabel.implicitWidth + implicitWidth + identity.spacing <= identity.titleRoom
                text: titleBar.projectFileName
                textFormat: Text.PlainText
                font.pixelSize: Theme.fontBody
                renderType: Theme.controlTextRenderType
                color: Theme.textMuted
                elide: Text.ElideMiddle
                maximumLineCount: 1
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
            height: Theme.controlHeight + 6
            radius: Theme.panelRadius
            color: Theme.panelInset
            border.color: Theme.border
            visible: !titleBar.welcomePage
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
            spacing: 5
            EchoIconButton {
                objectName: "undoProjectButton"
                source: "qrc:/EchoDesktop/icons/undo.svg"
                toolTipText: qsTr("Undo")
                visible: !titleBar.welcomePage
                enabled: titleBar.canUndo && !titleBar.editingBusy
                onClicked: titleBar.undoRequested()
            }
            EchoIconButton {
                objectName: "redoProjectButton"
                source: "qrc:/EchoDesktop/icons/redo.svg"
                toolTipText: qsTr("Redo")
                visible: !titleBar.welcomePage
                enabled: titleBar.canRedo && !titleBar.editingBusy
                onClicked: titleBar.redoRequested()
            }
            Rectangle { visible: !titleBar.welcomePage; Layout.preferredWidth: 1; Layout.preferredHeight: 14; color: Theme.border }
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
                visible: !titleBar.welcomePage
                enabled: titleBar.canSave
                onClicked: titleBar.saveRequested()
            }
            EchoIconButton {
                objectName: "closeProjectButton"
                source: "qrc:/EchoDesktop/icons/circle-x.svg"
                toolTipText: qsTr("Close project")
                icon.color: enabled ? Theme.destructiveText : Theme.textDisabled
                hoverSurfaceColor: Qt.alpha(Theme.destructiveText, 0.10)
                visible: titleBar.hasProject && !titleBar.welcomePage
                enabled: !titleBar.processing
                onClicked: titleBar.closeProjectRequested()
            }
            EchoIconButton {
                id: exportButton
                objectName: "exportAudioButton"
                source: "qrc:/EchoDesktop/icons/export.svg"
                text: qsTr("Export")
                showLabel: true
                toolTipText: qsTr("Export mix…")
                visible: !titleBar.welcomePage && titleBar.multitrack
                enabled: titleBar.hasSource && !titleBar.processing
                onClicked: titleBar.exportRequested()
                contentItem: Item {
                    implicitWidth: exportLabel.implicitWidth
                    implicitHeight: exportLabel.implicitHeight
                    Row {
                        id: exportLabel
                        anchors.centerIn: parent
                        spacing: 5
                        EchoIcon {
                            size: Theme.controlIconSize
                            source: exportButton.source
                            color: exportButton.icon.color
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                            text: exportButton.text
                            font: exportButton.font
                            renderType: Theme.controlTextRenderType
                            color: exportButton.enabled ? Theme.textPrimary : Theme.textDisabled
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                }
            }
            Rectangle { visible: !titleBar.welcomePage; Layout.preferredWidth: 1; Layout.preferredHeight: 14; color: Theme.border }
            EchoIconButton {
                objectName: "waveAssistantButton"
                source: "qrc:/EchoDesktop/icons/conversation.svg"
                toolTipText: qsTr("AI editing")
                visible: !titleBar.welcomePage || titleBar.assistantVisible
                selected: titleBar.assistantVisible
                onClicked: titleBar.assistantRequested()
            }
            EchoIconButton {
                objectName: "waveSettingsButton"
                source: "qrc:/EchoDesktop/icons/tune.svg"
                toolTipText: qsTr("Settings")
                onClicked: titleBar.settingsRequested()
            }
        }
    }
}
