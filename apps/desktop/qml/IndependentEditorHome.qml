//! Wave's welcome page, with editing actions and a bounded recent-project list.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: home
    required property var controller
    property bool generationAvailable: true
    readonly property var projects: controller.recentProjects || []
    signal openAudioRequested()
    signal recordRequested()
    signal openProjectRequested()
    signal generationRequested(var anchor)

    RowLayout {
        anchors.centerIn: parent
        width: Math.max(0, Math.min(896, home.width - 64))
        spacing: 40

        ColumnLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            Layout.alignment: Qt.AlignTop
            spacing: Theme.spaceMd

            RowLayout {
                spacing: Theme.spaceMd
                Rectangle {
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    radius: Theme.panelRadius
                    color: Theme.surfaceSubtle
                    EchoIcon {
                        anchors.centerIn: parent
                        source: "qrc:/EchoDesktop/icons/waveform.svg"
                        size: 26
                        color: Theme.textPrimary
                    }
                }
                Text {
                    text: "Wave"
                    color: Theme.textPrimary
                    font.pixelSize: 34
                    font.weight: Theme.documentTitleWeight
                    renderType: Theme.controlTextRenderType
                }
            }
            Text {
                text: qsTr("Drop audio here, or pick up where you left off.")
                Layout.fillWidth: true
                Layout.bottomMargin: Theme.spaceLg
                wrapMode: Text.Wrap
                color: Theme.textMuted
                font.pixelSize: Theme.fontReading
                renderType: Theme.controlTextRenderType
            }
            StartAction {
                objectName: "editorStart-audio"
                Layout.fillWidth: true
                primary: true
                text: qsTr("Open audio…")
                detail: qsTr("Edit, repair or arrange")
                glyph: "waveform"
                onClicked: home.openAudioRequested()
            }
            StartAction {
                objectName: "editorStart-project"
                Layout.fillWidth: true
                text: qsTr("Open project…")
                detail: qsTr("Continue a Wave or Echo project")
                glyph: "folder"
                onClicked: home.openProjectRequested()
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceMd
                StartAction {
                    objectName: "editorStart-record"
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    compact: true
                    text: qsTr("Record audio…")
                    detail: qsTr("Capture a new source")
                    glyph: "mic"
                    onClicked: home.recordRequested()
                }
                StartAction {
                    id: generateAction
                    objectName: "editorStart-generation"
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    compact: true
                    text: qsTr("Generate a sound…")
                    detail: qsTr("Sound effects, backgrounds or narration")
                    glyph: "sparkles"
                    enabled: home.generationAvailable
                    onClicked: home.generationRequested(generateAction)
                }
            }
        }

        Rectangle {
            objectName: "editorRecentCard"
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            Layout.preferredHeight: 408
            Layout.alignment: Qt.AlignTop
            radius: Theme.cardRadius
            color: Theme.panelRaised
            border.color: Theme.border

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 20
                spacing: Theme.spaceMd

                RowLayout {
                    spacing: Theme.spaceSm
                    EchoIcon {
                        source: "qrc:/EchoDesktop/icons/clock.svg"
                        size: 19
                        color: Theme.textSecondary
                    }
                    Text {
                        text: qsTr("Recent projects")
                        color: Theme.textPrimary
                        font.pixelSize: 17
                        font.weight: Font.DemiBold
                        renderType: Theme.controlTextRenderType
                    }
                }

                ListView {
                    id: recentList
                    objectName: "editorRecentProjects"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: home.projects
                    ScrollBar.vertical: ScrollBar {}
                    delegate: AbstractButton {
                        id: row
                        required property var modelData
                        required property int index
                        readonly property bool recovery: modelData.kind === "recovery"
                        readonly property string dateText: Qt.formatDateTime(new Date(Number(modelData.modifiedMillis)), "yyyy/MM/dd hh:mm")
                        objectName: "editorRecentProject-" + index
                        width: recentList.width
                        height: 54
                        horizontalPadding: Theme.spaceSm
                        verticalPadding: 0
                        hoverEnabled: true
                        Accessible.name: modelData.title + " · " + (recovery ? qsTr("Recoverable edit") : qsTr("Saved project")) + " · " + dateText
                        onClicked: home.controller.openRecentProject(modelData.path, recovery)
                        background: Rectangle {
                            color: row.down ? Theme.buttonGhostPressed : row.hovered ? Theme.buttonGhostHover : Theme.transparent
                            radius: Theme.controlRadius
                            border.width: row.visualFocus ? 2 : 0
                            border.color: Theme.focusRing
                            Behavior on color {
                                enabled: row.enabled && !row.down
                                ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
                            }
                        }
                        contentItem: RowLayout {
                            spacing: Theme.spaceSm
                            Rectangle {
                                Layout.preferredWidth: 32
                                Layout.preferredHeight: 32
                                radius: Theme.controlRadius
                                color: row.recovery ? Theme.warningSurface : Theme.surfaceSubtle
                                EchoIcon {
                                    anchors.centerIn: parent
                                    source: row.recovery ? "qrc:/EchoDesktop/icons/history.svg" : "qrc:/EchoDesktop/icons/waveform.svg"
                                    size: 16
                                    color: row.recovery ? Theme.warningText : Theme.textSecondary
                                }
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 3
                                Text {
                                    Layout.fillWidth: true
                                    text: row.modelData.title
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: Theme.textPrimary
                                    font.pixelSize: Theme.fontReading
                                    font.weight: Font.Medium
                                    renderType: Theme.controlTextRenderType
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: row.recovery ? qsTr("Recoverable edit") + " · " + qsTr("%1 sources").arg(row.modelData.sourceCount) : row.modelData.folder
                                    textFormat: Text.PlainText
                                    elide: Text.ElideMiddle
                                    color: row.recovery ? Theme.warningText : Theme.textMuted
                                    font.pixelSize: Theme.fontSection
                                    renderType: Theme.controlTextRenderType
                                }
                            }
                            Text {
                                text: row.dateText
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontMeta
                                renderType: Theme.controlTextRenderType
                            }
                        }
                    }

                    ColumnLayout {
                        anchors.centerIn: parent
                        width: Math.min(parent.width, 280)
                        visible: recentList.count === 0
                        spacing: 6
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("No recent projects yet")
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            color: Theme.textSecondary
                            font.pixelSize: Theme.fontReading
                            renderType: Theme.controlTextRenderType
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Saved projects and unfinished edits will appear here.")
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSection
                            renderType: Theme.controlTextRenderType
                        }
                    }
                }
            }
        }
    }

    component StartAction: AbstractButton {
        id: action
        required property string glyph
        required property string detail
        property bool primary: false
        property bool compact: false

        implicitHeight: compact ? 56 : 64
        padding: compact ? Theme.spaceSm : Theme.spaceMd
        hoverEnabled: true
        Accessible.name: text

        background: Rectangle {
            radius: Theme.cardRadius
            color: !action.enabled ? Theme.panelRaised : action.primary
                ? action.down ? Theme.primaryControlPressed : action.hovered ? Theme.primaryControlHover : Theme.primaryControl
                : action.down ? Theme.buttonGhostPressed : action.hovered ? Theme.buttonGhostHover : Theme.panelRaised
            border.width: action.visualFocus ? 2 : action.primary ? 0 : 1
            border.color: action.visualFocus ? Theme.focusRing : Theme.border
            Behavior on color {
                enabled: action.enabled && !action.down
                ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
            }
        }
        contentItem: RowLayout {
            spacing: action.compact ? Theme.spaceSm : Theme.spaceMd
            Rectangle {
                Layout.preferredWidth: action.compact ? 30 : 38
                Layout.preferredHeight: action.compact ? 30 : 38
                radius: Theme.controlRadius
                color: action.primary ? Qt.alpha(Theme.primaryControlText, 0.14) : Theme.surfaceSubtle
                EchoIcon {
                    anchors.centerIn: parent
                    source: "qrc:/EchoDesktop/icons/" + action.glyph + ".svg"
                    size: action.compact ? Theme.controlIconSize : 22
                    color: !action.enabled ? Theme.textDisabled : action.primary ? Theme.primaryControlText : Theme.textPrimary
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 3
                Text {
                    Layout.fillWidth: true
                    text: action.text
                    color: !action.enabled ? Theme.textDisabled : action.primary ? Theme.primaryControlText : Theme.textPrimary
                    font.pixelSize: action.compact ? Theme.fontBody : Theme.fontTitle
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    renderType: Theme.controlTextRenderType
                }
                Text {
                    Layout.fillWidth: true
                    text: action.detail
                    color: !action.enabled ? Theme.textDisabled : action.primary ? Qt.alpha(Theme.primaryControlText, 0.80) : Theme.textMuted
                    font.pixelSize: Theme.fontSection
                    elide: Text.ElideRight
                    renderType: Theme.controlTextRenderType
                }
            }
        }
    }
}
