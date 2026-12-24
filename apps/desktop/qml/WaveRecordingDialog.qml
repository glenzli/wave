//! Capture stays local. The editor imports a recording only after review.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop

Popup {
    id: dialog
    required property var shell
    required property var assembly
    property string inputId: ""
    property bool accepting: false
    property bool hasCandidate: String(waveRecording.candidate).length > 0
    parent: Overlay.overlay
    x: Math.round((parent.width - width) / 2)
    y: Math.round((parent.height - height) / 2)
    width: Math.min(430, parent.width - 32)
    padding: 18
    modal: true
    dim: true
    focus: true
    closePolicy: Popup.NoAutoClose
    background: Rectangle {
        radius: 10
        color: Theme.panelRaised
        border.color: Theme.border
    }

    function present(): void {
        if (shell.processing || !shell.flushDrafts())
            return;
        player.stop();
        materialPlayer.stop();
        waveRecording.refreshInputs();
        inputId = waveRecording.defaultInput || (waveRecording.inputs.length ? waveRecording.inputs[0].id : "");
        placeOnTimeline.checked = shell.multitrack && assembly.hasDocument;
        open();
    }
    function acceptRecording(): void {
        if (accepting || !hasCandidate || independentEditor.busy)
            return;
        materialPlayer.stop();
        accepting = true;
        independentEditor.importAudio([waveRecording.candidate]);
    }
    function discardAndClose(): void {
        materialPlayer.stop();
        waveRecording.discard();
        close();
    }
    function time(ms): string {
        const seconds = Math.floor(ms / 1000);
        return String(Math.floor(seconds / 60)).padStart(2, "0") + ":" + String(seconds % 60).padStart(2, "0") + "." + String(Math.floor(ms % 1000 / 100));
    }
    Connections {
        target: independentEditor
        function onAudioImported(ids): void {
            if (!dialog.accepting || !ids.length)
                return;
            dialog.accepting = false;
            if (placeOnTimeline.checked && assembly.hasDocument) {
                const asset = backend.listAssets().find(a => a.id === ids[0]);
                if (asset) {
                    const count = assembly.totalClipCount();
                    assembly.addLibraryAsset(asset, "material");
                    if (assembly.totalClipCount() === count)
                        assembly.revealMaterial(asset.id);
                }
            }
            dialog.discardAndClose();
        }
        function onStateChanged(): void {
            if (dialog.accepting && !independentEditor.busy)
                dialog.accepting = false;
        }
    }

    contentItem: ColumnLayout {
        spacing: 12
        RowLayout {
            Layout.fillWidth: true
            EchoIcon {
                source: "qrc:/EchoDesktop/icons/mic.svg"
                size: 18
                color: Theme.textPrimary
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("Record audio")
                font.pixelSize: 16
                font.weight: Font.DemiBold
                color: Theme.textPrimary
            }
            EchoIconButton {
                source: "qrc:/EchoDesktop/icons/refresh.svg"
                toolTipText: qsTr("Refresh inputs")
                enabled: !waveRecording.recording && !waveRecording.requesting && !dialog.accepting
                onClicked: {
                    waveRecording.refreshInputs();
                    if (!waveRecording.inputs.some(x => x.id === dialog.inputId))
                        dialog.inputId = waveRecording.defaultInput;
                }
            }
        }
        Text {
            text: qsTr("Input")
            color: Theme.textMuted
            font.pixelSize: Theme.fontMeta
        }
        EchoComboBox {
            Layout.fillWidth: true
            model: waveRecording.inputs
            textRole: "name"
            selectionIndex: waveRecording.inputs.findIndex(row => row.id === dialog.inputId)
            enabled: !waveRecording.recording && !waveRecording.requesting && !dialog.hasCandidate
            onActivated: dialog.inputId = waveRecording.inputs[currentIndex].id
        }
        Text {
            visible: !waveRecording.inputs.length
            text: qsTr("No audio input available")
            color: Theme.textMuted
            font.pixelSize: Theme.fontBody
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 99
            radius: 7
            border.color: Theme.border
            color: Theme.panelInset
            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8
                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        text: dialog.time(waveRecording.durationMillis)
                        color: Theme.textPrimary
                        font.pixelSize: 24
                        font.family: "Menlo"
                        Layout.fillWidth: true
                    }
                    Rectangle {
                        visible: waveRecording.recording && !waveRecording.paused
                        width: 9
                        height: 9
                        radius: 5
                        color: "#d14e53"
                    }
                    EchoIconButton {
                        visible: dialog.hasCandidate
                        source: materialPlayer.active ? "qrc:/EchoDesktop/icons/stop.svg" : "qrc:/EchoDesktop/icons/play.svg"
                        toolTipText: qsTr("Audition recording")
                        onClicked: materialPlayer.active ? materialPlayer.stop() : materialPlayer.play(waveRecording.candidatePath)
                    }
                }
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 7
                    radius: 3
                    color: Theme.control
                    Rectangle {
                        height: parent.height
                        width: Math.min(1, Math.max(0, waveRecording.peak)) * parent.width
                        radius: 3
                        color: waveRecording.peak >= .98 ? "#d14e53" : Theme.accent
                    }
                }
                Text {
                    text: waveRecording.formatDescription || qsTr("Recording stays local")
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMeta
                }
            }
        }
        EchoCheckBox {
            id: placeOnTimeline
            visible: shell.multitrack && assembly.hasDocument
            text: qsTr("Place recording on selected track at playhead")
            enabled: !waveRecording.recording && !dialog.accepting
            font.pixelSize: Theme.fontBody
        }
        Text {
            Layout.fillWidth: true
            visible: !!waveRecording.error || dialog.accepting || !!independentEditor.errorText
            text: dialog.accepting ? qsTr("Importing recording…") : waveRecording.error || independentEditor.errorText
            wrapMode: Text.WordWrap
            color: Theme.warningText
            font.pixelSize: Theme.fontBody
        }
        RowLayout {
            Layout.fillWidth: true
            EchoButton {
                text: dialog.hasCandidate ? qsTr("Discard recording") : qsTr("Cancel")
                ghost: true
                enabled: !waveRecording.recording && !waveRecording.requesting && !dialog.accepting
                onClicked: dialog.discardAndClose()
            }
            Item {
                Layout.fillWidth: true
            }
            EchoButton {
                visible: waveRecording.recording
                text: waveRecording.paused ? qsTr("Resume") : qsTr("Pause")
                ghost: true
                onClicked: waveRecording.togglePause()
            }
            EchoButton {
                text: waveRecording.recording ? qsTr("Stop recording") : dialog.hasCandidate ? qsTr("Add to project") : qsTr("Start recording")
                enabled: !waveRecording.requesting && !dialog.accepting && (waveRecording.recording || dialog.hasCandidate || dialog.inputId.length > 0)
                backgroundColor: waveRecording.recording ? "#d14e53" : Theme.accent
                onClicked: waveRecording.recording ? waveRecording.stop() : dialog.hasCandidate ? dialog.acceptRecording() : waveRecording.start(dialog.inputId)
            }
        }
    }
}
