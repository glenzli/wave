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
    property bool applyingPreset: false
    readonly property string outputMode: delivery.currentValue || "mix"
    readonly property bool exportingFolder: outputMode !== "mix"
    readonly property var exportSettings: settings.options
    readonly property var presets: [
        {key: "custom", label: qsTr("Custom settings")},
        {key: "master", label: qsTr("WAV master"), mode: "mix", format: "wav_pcm24"},
        {key: "archive", label: qsTr("FLAC archive"), mode: "mix", format: "flac24"},
        {key: "review", label: qsTr("AAC review copy"), mode: "mix", format: "aac_m4a"},
        {key: "package", label: qsTr("Complete delivery"), mode: "package", format: "wav_pcm24"}
    ]
    readonly property int packageFileCount: revision ? 1 + revision.tracks.length + (revision.buses || []).length
        + revision.tracks.filter(track => !track.outputBusId).length : 0

    function applyPreset(key: string): bool {
        const index = presets.findIndex(item => item.key === key);
        if (index < 0) return false;
        if (index > 0) {
            const spec = presets[index];
            applyingPreset = true;
            delivery.currentIndex = delivery.indexOfValue(spec.mode);
            settings.configure({format: spec.format, sampleRate: 48000, channels: 2, bitrateKbps: 192,
                includeMemoryInfo: settings.includeMemoryInfo});
            destination = "";
            applyingPreset = false;
        }
        preset.currentIndex = index;
        return true;
    }
    function refreshPreset(): void {
        const spec = presets[preset.currentIndex];
        if (!applyingPreset && spec && spec.mode && (outputMode !== spec.mode
            || exportSettings.format !== spec.format || exportSettings.sampleRate !== 48000
            || exportSettings.channels !== 2 || (spec.format === "aac_m4a" && exportSettings.bitrateKbps !== 192)))
            preset.currentIndex = 0;
    }
    function requestExport(): bool {
        if (!revision || !destination.toString().length || exporter.running)
            return false;
        const start = timeRange ? timeRange.start : 0;
        const end = timeRange ? timeRange.end : 0;
        exporter.exportOptions = exportSettings;
        if (outputMode === "package")
            exporter.exportDeliveryPackage(revision, destination, start, end);
        else if (exportingFolder)
            exporter.exportStems(revision, destination, outputMode === "buses", start, end);
        else
            exporter.exportAssembly(revision, destination, start, end);
        close();
        return true;
    }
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
        title: qsTr("Choose an output folder")
        onAccepted: dialog.destination = selectedFolder
    }
    contentItem:ColumnLayout {
        spacing:14
        Text { text:qsTr("Export multitrack audio");color:Theme.textPrimary;font.pixelSize:20;font.weight:Font.DemiBold }
        EchoComboBox {
            id: preset
            objectName: "assemblyExportPreset"
            Layout.fillWidth: true
            Accessible.name: qsTr("Delivery preset")
            model: dialog.presets
            textRole: "label"
            onActivated: index => dialog.applyPreset(dialog.presets[index].key)
        }
        EchoComboBox {
            id: delivery
            objectName: "assemblyExportMode"
            Layout.fillWidth: true
            Accessible.name: qsTr("Output")
            model: [
                {key: "mix", label: qsTr("Mixdown")},
                {key: "tracks", label: qsTr("Separate tracks")},
                {key: "buses", label: qsTr("Buses and direct tracks")},
                {key: "package", label: qsTr("Master, buses and tracks")}
            ]
            textRole: "label"
            valueRole: "key"
            onActivated: {
                dialog.destination = "";
                dialog.refreshPreset();
            }
        }
        Text {
            Layout.fillWidth: true
            visible: dialog.exportingFolder
            text: dialog.outputMode === "package"
                ? qsTr("%1 aligned audio files and a delivery manifest from this project revision.").arg(dialog.packageFileCount)
                : dialog.outputMode === "tracks"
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
        AudioExportSettings {
            id: settings
            Layout.fillWidth: true
            onOptionsChanged: Qt.callLater(dialog.refreshPreset)
        }
        Text { Layout.fillWidth:true;text:qsTr("Source labels stay embedded in the delivered audio.");wrapMode:Text.WordWrap;color:Theme.textSecondary;font.pixelSize:Theme.fontMeta }
        RowLayout {
            Layout.fillWidth:true
            Text { Layout.fillWidth:true;elide:Text.ElideMiddle;text:dialog.destination.toString() || qsTr("Choose a destination");color:Theme.textSecondary;font.pixelSize:Theme.fontBody }
            EchoButton {
                text: qsTr("Choose…"); ghost: true
                onClicked: if (dialog.exportingFolder) folderDialog.open(); else fileDialog.open()
            }
        }
        RowLayout {
            Layout.alignment:Qt.AlignRight
            EchoButton { text:qsTr("Cancel");ghost:true;onClicked:dialog.close() }
            EchoButton {
                objectName: "assemblyStartExport"
                text: qsTr("Export")
                enabled: !!dialog.revision && dialog.destination.toString().length > 0 && !dialog.exporter.running
                onClicked: dialog.requestExport()
            }
        }
    }
}
