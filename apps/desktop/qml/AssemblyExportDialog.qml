import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import "Timecode.js" as Timecode
Popup {
    id:dialog
    required property var exporter
    property var revision:null
    property var timeRange: null
    property url destination
    readonly property bool exportingStems: delivery.currentIndex !== 0
    parent:Overlay.overlay
    x:Math.round((parent.width-width)/2);y:Math.round((parent.height-height)/2)
    width:Math.min(520,parent.width-32);padding:20;modal:true;dim:true;focus:true
    background:Rectangle { radius:12;color:Theme.panelRaised;border.color:Theme.border }
    onOpened:destination=""
    FileDialog {
        id:fileDialog;title:qsTr("Export assembly mixdown");fileMode:FileDialog.SaveFile
        defaultSuffix:settings.extension;nameFilters:[qsTr("Audio file (*.%1)").arg(settings.extension)]
        onAccepted:dialog.destination=selectedFile
    }
    FolderDialog {
        id: folderDialog
        title: qsTr("Choose a folder for stems")
        onAccepted: dialog.destination = selectedFolder
    }
    contentItem:ColumnLayout {
        spacing:14
        Text { text:qsTr("Export multitrack audio");color:Theme.textPrimary;font.pixelSize:20;font.weight:Font.DemiBold }
        EchoComboBox {
            id: delivery
            objectName: "assemblyExportMode"
            Layout.fillWidth: true
            Accessible.name: qsTr("Output")
            model: [qsTr("Mixdown"), qsTr("Separate tracks"), qsTr("Buses and direct tracks")]
            onActivated: dialog.destination = ""
        }
        Text {
            Layout.fillWidth: true
            visible: dialog.exportingStems
            text: delivery.currentIndex === 1
                ? qsTr("Each track includes its inserts, fader and pan. All files start at the same time.")
                : qsTr("Bus stems include their routing and effects. Tracks routed to the main output get separate files.")
            wrapMode: Text.WordWrap
            color: Theme.textSecondary
        }
        Text {
            visible: !!dialog.timeRange
            Layout.fillWidth: true
            text: dialog.timeRange ? qsTr("Time selection · %1 – %2")
                .arg(Timecode.format(dialog.timeRange.start)).arg(Timecode.format(dialog.timeRange.end)) : ""
            color: Theme.textSecondary
        }
        AudioExportSettings { id:settings;Layout.fillWidth:true }
        Text { Layout.fillWidth:true;text:qsTr("Source labels stay embedded in the delivered audio.");wrapMode:Text.WordWrap;color:Theme.textSecondary;font.pixelSize:Theme.fontMeta }
        RowLayout {
            Layout.fillWidth:true
            Text { Layout.fillWidth:true;elide:Text.ElideMiddle;text:dialog.destination.toString() || qsTr("Choose a destination");color:Theme.textSecondary;font.pixelSize:Theme.fontBody }
            EchoButton {
                text: qsTr("Choose…"); ghost: true
                onClicked: if (dialog.exportingStems) folderDialog.open(); else fileDialog.open()
            }
        }
        RowLayout {
            Layout.alignment:Qt.AlignRight
            EchoButton { text:qsTr("Cancel");ghost:true;onClicked:dialog.close() }
            EchoButton {
                objectName: "assemblyStartExport"
                text: qsTr("Export")
                enabled: !!dialog.revision && dialog.destination.toString().length > 0
                onClicked: {
                    dialog.exporter.exportOptions = settings.options;
                    if (dialog.exportingStems)
                        dialog.exporter.exportStems(dialog.revision, dialog.destination, delivery.currentIndex === 2,
                            dialog.timeRange ? dialog.timeRange.start : 0, dialog.timeRange ? dialog.timeRange.end : 0);
                    else if (dialog.timeRange)
                        dialog.exporter.exportAssembly(dialog.revision, dialog.destination, dialog.timeRange.start, dialog.timeRange.end);
                    else
                        dialog.exporter.exportAssembly(dialog.revision, dialog.destination);
                    dialog.close();
                }
            }
        }
    }
}
