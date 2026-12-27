//! Local pitch-preserving clip-speed review and adoption.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Timecode.js" as Timecode

Popup {
    id: dialog
    objectName: "clipSpeedDialog"
    required property var shell
    required property var workspace
    property string projectId: ""
    property real revisionId: 0
    property string clipId: ""
    property string sourceTitle: ""
    property real sourceDuration: 0
    property alias speedPercent: speed.value
    readonly property real resultDuration: Math.round(sourceDuration * 100 / speed.value)
    readonly property bool validSpeed: speed.value !== 100 && resultDuration > 0 && resultDuration <= 3600000
    readonly property bool auditioning: materialPlayer.playing && !!clipSpeedController.candidatePath

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(450, parent.width - 32)
    padding: Theme.spaceLg
    modal: true
    focus: true
    closePolicy: Popup.NoAutoClose
    background: Rectangle { radius: Theme.dialogRadius; color: Theme.panelRaised; border.color: Theme.border }

    function present(): bool {
        if (!workspace.selectedClip || workspace.selectionCount !== 1 || clipSpeedController.busy)
            return false;
        workspace.stopPlayback();
        materialPlayer.stop();
        clipSpeedController.cancel();
        projectId = workspace.document.id;
        revisionId = workspace.document.revisionId;
        clipId = workspace.selectedClip.id;
        sourceTitle = workspace.sourceName(workspace.selectedClip);
        sourceDuration = workspace.selectedClip.sourceEndMillis - workspace.selectedClip.sourceStartMillis;
        speed.value = 125;
        open();
        speed.forceActiveFocus();
        return true;
    }

    function audition(): void {
        if (!validSpeed || clipSpeedController.busy)
            return;
        if (auditioning) {
            materialPlayer.stop();
        } else if (clipSpeedController.candidatePath) {
            materialPlayer.play(clipSpeedController.candidatePath);
        } else {
            clipSpeedController.prepare(projectId, revisionId, clipId, speed.value);
        }
    }

    function apply(): void {
        if (!clipSpeedController.candidatePath || clipSpeedController.busy)
            return;
        materialPlayer.stop();
        clipSpeedController.apply(qsTr("%1 · %2% speed").arg(sourceTitle).arg(speed.value));
    }

    onClosed: {
        materialPlayer.stop();
        clipSpeedController.cancel();
    }

    Connections {
        target: clipSpeedController
        function onAuditionReady(): void {
            if (dialog.visible) materialPlayer.play(clipSpeedController.candidatePath);
        }
        function onApplied(revision): void {
            dialog.workspace.acceptClipRevision(revision);
            dialog.shell.refreshSources();
            dialog.shell.projectDirty = true;
            dialog.close();
        }
    }

    contentItem: ColumnLayout {
        spacing: Theme.spaceMd
        Label { text: qsTr("Clip speed"); font.pixelSize: Theme.fontBody; font.weight: Font.DemiBold; color: Theme.textPrimary }
        Label { Layout.fillWidth: true; text: dialog.sourceTitle; elide: Text.ElideRight; color: Theme.textSecondary }
        RowLayout {
            Layout.fillWidth: true
            Label { Layout.fillWidth: true; text: qsTr("Speed (%)"); color: Theme.textPrimary }
            SpinBox {
                id: speed
                objectName: "clipSpeedPercent"
                Accessible.name: qsTr("Speed (%)")
                from: 50; to: 200; value: 125; editable: true
                enabled: !clipSpeedController.busy
                onValueModified: {
                    materialPlayer.stop();
                    clipSpeedController.cancel();
                }
            }
        }
        Label {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: qsTr("Keep pitch · %1 → %2").arg(Timecode.format(dialog.sourceDuration)).arg(Timecode.format(dialog.resultDuration))
            color: Theme.textSecondary
        }
        Label {
            Layout.fillWidth: true
            visible: clipSpeedController.errorText.length > 0 || dialog.resultDuration > 3600000 || clipSpeedController.busy
            wrapMode: Text.Wrap
            text: clipSpeedController.errorText || (dialog.resultDuration > 3600000
                ? qsTr("The resulting clip must be one hour or less.")
                : clipSpeedController.applying ? qsTr("Applying clip speed…") : qsTr("Preparing speed preview…"))
            color: clipSpeedController.errorText || dialog.resultDuration > 3600000 ? Theme.warningText : Theme.textMuted
        }
        RowLayout {
            Layout.fillWidth: true
            EchoButton {
                objectName: "auditionClipSpeed"
                text: dialog.auditioning ? qsTr("Stop preview") : qsTr("Audition speed")
                enabled: dialog.validSpeed && !clipSpeedController.busy
                onClicked: dialog.audition()
            }
            Item { Layout.fillWidth: true }
            EchoButton { text: qsTr("Cancel"); ghost: true; enabled: !clipSpeedController.applying; onClicked: dialog.close() }
            EchoButton {
                objectName: "applyClipSpeed"
                text: qsTr("Apply speed")
                enabled: !clipSpeedController.busy && !!clipSpeedController.candidatePath
                onClicked: dialog.apply()
            }
        }
    }
}
