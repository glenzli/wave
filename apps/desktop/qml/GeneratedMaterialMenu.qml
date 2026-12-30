//! Shared entry for separate generated material types and their review dialogs.
import QtQuick
import QtQuick.Controls
EchoMenu {
    id: menu
    property string assemblyId: ""
    readonly property alias soundMaterialDialog: soundDialog
    readonly property alias voiceDialog: narrationDialog
    signal materialAccepted(string assetId)
    function presentProposal(action, text, seconds) {
        if(action==="generate_narration") narrationDialog.present(undefined,text,undefined);
        else soundDialog.present(action==="generate_music"?"stable_audio_3_small_music":"stable_audio_3_small_sfx",text,seconds);
    }
    EchoMenuItem {
        objectName: "generateSoundEffectAction"
        text: qsTr("Sound effect or background…")
        icon.source: "qrc:/EchoDesktop/icons/waveform.svg"
        enabled: !generatedSoundMaterial.running && !generatedSoundMaterial.accepting
        onTriggered: soundDialog.present("stable_audio_3_small_sfx")
    }
    EchoMenuItem {
        objectName: "generateMusicAction"
        text: qsTr("Music background…")
        icon.source: "qrc:/EchoDesktop/icons/sparkles.svg"
        enabled: !generatedSoundMaterial.running && !generatedSoundMaterial.accepting
        onTriggered: soundDialog.present("stable_audio_3_small_music")
    }
    EchoMenuItem {
        objectName: "generateNarrationAction"
        text: qsTr("Narration…")
        icon.source: "qrc:/EchoDesktop/icons/mic.svg"
        enabled: !generatedNarration.running && !generatedNarration.accepting
        onTriggered: narrationDialog.present()
    }
    EchoMenuItem {
        visible: generatedSoundMaterial.running || generatedNarration.running
        enabled: false
        text: qsTr("A local generation is still finishing…")
    }
    GeneratedSoundMaterialDialog { id: soundDialog; assemblyId: menu.assemblyId; onMaterialAccepted: assetId => menu.materialAccepted(assetId) }
    GeneratedNarrationDialog { id: narrationDialog; assemblyId: menu.assemblyId; onMaterialAccepted: assetId => menu.materialAccepted(assetId) }
}
