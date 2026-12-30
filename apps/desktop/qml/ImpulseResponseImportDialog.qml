pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import EchoDesktop

Dialog {
    id: dialog

    modal: true
    anchors.centerIn: Overlay.overlay
    width: Math.min(520, (Overlay.overlay?.width ?? 552) - 2 * Theme.spaceLg)
    background: Rectangle {
        color: Theme.panelRaised
        radius: Theme.dialogRadius
        border.color: Theme.borderStrong
    }
    title: qsTr("Import impulse response")
    standardButtons: Dialog.Cancel

    function present(): void {
        sourcePath.text = "";
        displayName.text = "";
        creator.text = "";
        sourceUrl.text = "";
        attribution.text = "";
        spdx.text = "CC0-1.0";
        rights.currentIndex = 0;
        layout.currentIndex = 0;
        open();
        wavPicker.open();
    }

    FileDialog {
        id: wavPicker
        title: qsTr("Choose a local WAV impulse response")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("WAV audio (*.wav)")]
        onAccepted: {
            sourcePath.text = selectedFile.toLocalFile();
            if (displayName.text.length === 0)
                displayName.text = selectedFile.toString().split("/").pop().replace(/\.wav$/i, "");
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 10

        Text {
            Layout.fillWidth: true
            text: qsTr("Wave preserves the original WAV, a canonical prepared copy, and the rights declaration.")
            color: Theme.textSecondary
            font.pixelSize: Theme.fontMeta
            wrapMode: Text.WordWrap
        }

        EchoTextField {
            id: sourcePath
            Layout.fillWidth: true
            readOnly: true
            placeholderText: qsTr("Local WAV file")
        }
        EchoTextField {
            id: displayName
            Layout.fillWidth: true
            placeholderText: qsTr("Display name")
        }
        EchoTextField {
            id: creator
            Layout.fillWidth: true
            placeholderText: qsTr("Creator (optional)")
        }
        EchoTextField {
            id: sourceUrl
            Layout.fillWidth: true
            placeholderText: qsTr("Source URL (optional)")
        }
        EchoTextField {
            id: attribution
            Layout.fillWidth: true
            placeholderText: qsTr("Attribution (optional)")
        }

        EchoComboBox {
            id: layout
            Layout.fillWidth: true
            model: [qsTr("Mono or stereo (parallel)"), qsTr("True stereo · LL / LR / RL / RR")]
        }

        Text {
            Layout.fillWidth: true
            visible: layout.currentIndex === 1
            text: qsTr("Choose this only for a four-channel WAV explicitly ordered LL, LR, RL, RR.")
            color: Theme.textSecondary
            font.pixelSize: Theme.fontMeta
            wrapMode: Text.WordWrap
        }

        EchoComboBox {
            id: rights
            Layout.fillWidth: true
            model: [qsTr("SPDX or public licence"), qsTr("My recording · no redistribution")]
        }

        EchoTextField {
            id: spdx
            Layout.fillWidth: true
            visible: rights.currentIndex === 0
            placeholderText: qsTr("SPDX expression, for example CC0-1.0")
        }

        Text {
            Layout.fillWidth: true
            visible: impulseResponseController.errorText.length > 0
            text: impulseResponseController.errorText
            color: Theme.warningText
            font.pixelSize: Theme.fontMeta
            wrapMode: Text.WordWrap
        }

        RowLayout {
            Layout.alignment: Qt.AlignRight

            EchoButton {
                text: qsTr("Choose another file")
                ghost: true
                enabled: !impulseResponseController.busy
                onClicked: wavPicker.open()
            }
            EchoButton {
                text: impulseResponseController.busy ? qsTr("Importing…") : qsTr("Import")
                enabled: !impulseResponseController.busy && sourcePath.text.length > 0 && displayName.text.trim().length > 0 && (rights.currentIndex === 1 || spdx.text.trim().length > 0)
                onClicked: impulseResponseController.importLocalWavWithLayout(sourcePath.text, layout.currentIndex === 1 ? "true_stereo_ll_lr_rl_rr" : "mono_or_stereo", displayName.text, creator.text, sourceUrl.text, attribution.text, rights.currentIndex === 0 ? "spdx" : "user_owned_no_redistribution", spdx.text, "")
            }
        }
    }

    Connections {
        target: impulseResponseController
        function onImported(value): void {
            dialog.close();
        }
    }
}
