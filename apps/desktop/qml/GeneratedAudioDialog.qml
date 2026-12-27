//! Candidate review lifecycle shared by independent narration, sound effects and music sources.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
Popup {
    id: dialog
    required property var controller
    property bool soundMaterial: false
    property string controlPrefix: soundMaterial ? "soundMaterial" : "narration"
    property string assemblyId: ""
    property string targetAssembly: ""
    property bool reviewed: false
    property var heardCandidates: ({})
    readonly property string selectedCandidateId: dialog.controller.selectedCandidateId
    property string playbackError: ""
    property string previewPath:""
    property bool previewOwned:false
    property var soundDrafts: ({})
    property string draftModelChoice: ""
    readonly property bool durationValid: !soundMaterial || duration.contentItem.acceptableInput
    readonly property bool hasCandidates: controller.candidates.length>0
    readonly property var soundModels: [
        {choice:"stable_audio_3_small_sfx",title:qsTr("Sound effects and ambience")},
        {choice:"stable_audio_3_small_music",title:qsTr("Short background music")}
    ]
    readonly property string modelChoice: soundModels[Math.max(0,modelPicker.currentIndex)].choice
    readonly property bool musicMode: soundMaterial && (modelChoice === "stable_audio_3_small_music" || modelChoice === "openai_sound_subscription_music")
    property bool subscriptionSelected: false
    property string selectedVoiceId: ""
    property string voiceSearch: ""
    readonly property bool voiceNeeded: !soundMaterial && subscriptionSelected
    readonly property var voiceProfiles: voiceNeeded ? (controller.subscriptionVoices || []).filter(voice => voice.description.toLowerCase().includes(voiceSearch.toLowerCase())) : []
    readonly property string generationModel: soundMaterial && subscriptionSelected ? (musicMode ? "openai_sound_subscription_music" : "openai_sound_subscription") : modelChoice
    function selectSubscription(selected) {
        subscriptionSelected = selected;
        if (voiceNeeded)
            controller.loadSubscriptionVoices(inferencePrefs.runtimeEndpoint);
    }
    function chooseSubscriptionVoice(voiceId) {
        if ((controller.subscriptionVoices || []).some(voice => voice.voice_id === voiceId))
            selectedVoiceId = voiceId;
    }
    // QML string iteration counts UTF-16 units; the backend counts Unicode scalars.
    readonly property int characterCount: input.text.trim().replace(/[\uD800-\uDBFF][\uDC00-\uDFFF]/g,"_").length
    readonly property bool privateProject: backend.independentEditing
    readonly property var receipt: dialog.controller.detailsJson ? JSON.parse(dialog.controller.detailsJson) : null
    readonly property bool busy: dialog.controller.running || dialog.controller.accepting
    signal materialAccepted(string assetId)
    parent: Overlay.overlay
    x: Math.round((parent.width-width)/2); y: Math.round((parent.height-height)/2)
    width: Math.min(720,parent.width-32); height: Math.min(soundMaterial ? 640 : 560,parent.height-32)
    padding: 24; modal: true; dim: true; focus: true
    closePolicy: dialog.controller.accepting ? Popup.NoAutoClose : Popup.CloseOnEscape
    background: Rectangle { radius: 12; color: Theme.panelRaised; border.color: Theme.border }
    Component.onCompleted: draftModelChoice=modelChoice
    // Qt's editable SpinBox may still hold uncommitted text when a macOS button
    // is clicked. Capture the displayed value before taking a request snapshot.
    function commitDuration() {
        if (!durationValid) { duration.contentItem.forceActiveFocus(); return false; }
        duration.value=duration.valueFromText(duration.contentItem.text,duration.locale);
        duration.contentItem.text=duration.displayText;
        return true;
    }
    function switchDraft(choice) {
        if (!soundMaterial || choice===draftModelChoice) return;
        if (durationValid) commitDuration();
        soundDrafts[draftModelChoice]={text:input.text,seconds:duration.value,ambience:ambience.checked};
        draftModelChoice=choice;
        const draft=soundDrafts[choice] || {text:"",seconds:10,ambience:false};
        input.text=draft.text; duration.value=draft.seconds; duration.contentItem.text=duration.displayText;
        ambience.checked=draft.ambience; preset.currentIndex=0;
    }
    function timeLabel(millis) {
        const seconds=Math.max(0,Math.floor(millis/1000));
        return Math.floor(seconds/60)+":"+(seconds%60).toString().padStart(2,"0");
    }
    function present(choice, proposalText, proposalSeconds) {
        if (busy) return;
        dialog.controller.discard(); heardCandidates=({}); reviewed=false; playbackError="";
        subscriptionSelected=false; selectedVoiceId=""; voiceSearch="";
        if (soundMaterial) modelPicker.currentIndex=choice==="stable_audio_3_small_music" ? 1 : 0;
        if (typeof proposalText === "string") {
            if(soundMaterial && draftModelChoice!==modelChoice) switchDraft(modelChoice);
            input.text=proposalText;
            if(soundMaterial && Number.isInteger(proposalSeconds)) {
                duration.value=proposalSeconds; duration.contentItem.text=duration.displayText;
            }
            ambience.checked=false;
        }
        targetAssembly=assemblyId; collect.checked=false;
        open(); input.forceActiveFocus();
    }
    function modelName() {
        if (!receipt) return "";
        const job=receipt.runtime.job;
        if (job.deployment === "openai_sound_subscription") return qsTr("OpenAI Sound · subscription");
        if (job.model_profile==="stable_audio_3_sm_sfx") return "Stable Audio 3 · Small-SFX";
        if (job.model_profile==="stable_audio_3_sm_music") return "Stable Audio 3 · Small-Music";
        if (job.model_profile==="stable_audio_open_small") return "Stable Audio Open Small";
        const hub=/models--[^/]+--([^/]+)/.exec(job.physical_model || "");
        return hub ? hub[1] : (job.model_profile || job.physical_model || "").split("/").pop();
    }
    function stopPreview() {
        const owned = previewOwned;
        previewOwned=false;previewPath="";
        if (owned) candidatePlayer.stop();
    }
    function generatePreview() {
        if (controller.running) { controller.stop(); return; }
        if (busy || !characterCount || characterCount>500 || controller.candidates.length>=3) return;
        if(soundMaterial && !commitDuration()) return;
        stopPreview(); playbackError="";
        if (soundMaterial)
            controller.requestSoundMaterial(input.text, duration.value, !musicMode && ambience.checked, inferencePrefs.runtimeEndpoint, generationModel);
        else if (voiceNeeded)
            controller.requestSubscriptionNarration(input.text, selectedVoiceId, inferencePrefs.runtimeEndpoint);
        else
            controller.request(input.text, inferencePrefs.runtimeEndpoint);
    }
    function auditionPreview() {
        if(busy || !receipt) return;
        if(previewOwned && candidatePlayer.active) { candidatePlayer.togglePause(); return; }
        if(player.playing) player.togglePause();
        materialPlayer.stop();
        previewPath=controller.audioPath;
        if(!previewPath) return;
        playbackError="";previewOwned=true;candidatePlayer.play(previewPath);
    }
    function keepPreview() {
        if(busy || !receipt || !reviewed || playbackError) return;
        stopPreview(); controller.accept(targetAssembly,!privateProject&&(!targetAssembly||collect.checked));
    }
    onSelectedCandidateIdChanged: {
        stopPreview(); reviewed=heardCandidates[selectedCandidateId]===true; playbackError="";
        const id=selectedCandidateId;
        Qt.callLater(() => {
            if (!id || id!==dialog.selectedCandidateId || !dialog.receipt) return;
            const fromSubscription = dialog.receipt.runtime.job.deployment === "openai_sound_subscription";
            const request = dialog.receipt.request || {};
            dialog.selectSubscription(fromSubscription);
            if (dialog.soundMaterial) {
                const choice = request.model_choice;
                modelPicker.currentIndex = choice === "stable_audio_3_small_music" || choice === "openai_sound_subscription_music" ? 1 : 0;
                if (Number.isInteger(request.duration_seconds)) {
                    duration.value=request.duration_seconds;
                    duration.contentItem.text=duration.displayText;
                }
                ambience.checked=dialog.receipt.material_category==="ambience";
            } else {
                dialog.selectedVoiceId = request.voice_id || "";
                dialog.voiceSearch = "";
            }
            input.text=dialog.receipt.input_text || "";
        });
    }
    onClosed: { stopPreview(); dialog.controller.discard(); }
    Connections {
        target:candidatePlayer
        function onStateChanged(){
            if(dialog.previewOwned&&candidatePlayer.errorText)
                dialog.playbackError=qsTr("This candidate could not be played. Generate it again.");
        }
        function onPositionChanged() {
            if (!dialog.previewOwned || dialog.reviewed || candidatePlayer.position <= 0
                || candidatePlayer.errorText || !dialog.selectedCandidateId || dialog.previewPath !== dialog.controller.audioPath)
                return;
            const heard=Object.assign({},dialog.heardCandidates);
            heard[dialog.selectedCandidateId]=true; dialog.heardCandidates=heard; dialog.reviewed=true;
        }
    }
    Connections {
        target: dialog.controller
        function onAccepted(assetId) {
            if (!dialog.visible) return;
            backend.refresh(); dialog.materialAccepted(assetId); dialog.close();
        }
    }
    contentItem: ColumnLayout {
        spacing: 12
        RowLayout {
            Layout.fillWidth: true
            Text { Layout.fillWidth: true; text: dialog.soundMaterial ? (dialog.musicMode ? qsTr("Create background music") : qsTr("Create sound effects")) : qsTr("Add a narration"); color: Theme.textPrimary; font.pixelSize: 20; font.weight: Font.DemiBold }
            Text { text: qsTr("AI generated"); color: Theme.warningText; font.pixelSize: Theme.fontMeta; font.weight: Font.Medium }
        }
        Text { Layout.fillWidth: true; text: dialog.soundMaterial ? qsTr("Describe a sound effect or short music background. Listen to each candidate, then keep the one that fits.") : qsTr("Write a short narration to accompany your sound. Preview it before keeping it as a separate, clearly marked material."); color: Theme.textSecondary; font.pixelSize: Theme.fontBody; wrapMode: Text.WordWrap }
        ScrollView {
            id: body; objectName: dialog.controlPrefix+"Body"
            Layout.fillWidth: true; Layout.fillHeight: true; Layout.minimumHeight: 0; Layout.preferredHeight: 1; clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ColumnLayout {
                width: body.availableWidth; spacing: 12
                EchoComboBox {
                    id: generationProvider
                    objectName: dialog.controlPrefix + "Provider"
                    Layout.fillWidth: true
                    textRole: "title"
                    model: [
                        { title: dialog.soundMaterial ? qsTr("Stable Audio 3 · local") : qsTr("Qwen3 TTS · local") },
                        { title: qsTr("OpenAI Sound · subscription") }
                    ]
                    selectionIndex: dialog.subscriptionSelected ? 1 : 0
                    Accessible.name: qsTr("Generation model")
                    enabled: !dialog.busy
                    onActivated: dialog.selectSubscription(currentIndex === 1)
                }
                Text {
                    Layout.fillWidth: true
                    visible: dialog.subscriptionSelected
                    text: qsTr("OpenAI receives the requested text and uses your Codex subscription allowance.")
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontMeta
                    wrapMode: Text.WordWrap
                }
                RowLayout {
                    visible: dialog.voiceNeeded
                    Layout.fillWidth: true
                    EchoTextField {
                        Layout.fillWidth: true
                        placeholderText: qsTr("Search synthetic voices")
                        text: dialog.voiceSearch
                        enabled: !dialog.busy
                        onTextEdited: dialog.voiceSearch = text
                    }
                    EchoIconButton {
                        source: "qrc:/EchoDesktop/icons/refresh.svg"
                        toolTipText: qsTr("Load OpenAI voices")
                        enabled: dialog.voiceNeeded && !dialog.controller.loadingSubscriptionVoices && !dialog.busy
                        onClicked: dialog.controller.loadSubscriptionVoices(inferencePrefs.runtimeEndpoint)
                    }
                }
                EchoComboBox {
                    id: voicePicker
                    objectName: "narrationSubscriptionVoice"
                    visible: dialog.voiceNeeded && dialog.voiceProfiles.length > 0
                    Layout.fillWidth: true
                    textRole: "description"
                    model: [{voice_id: "", description: qsTr("Select a synthetic voice")}].concat(dialog.voiceProfiles)
                    selectionIndex: Math.max(0, model.findIndex(voice => voice.voice_id === dialog.selectedVoiceId))
                    enabled: !dialog.busy
                    Accessible.name: qsTr("Select a synthetic voice")
                    onActivated: if (currentIndex > 0) dialog.chooseSubscriptionVoice(model[currentIndex].voice_id)
                }
                Text {
                    visible: dialog.voiceNeeded && (dialog.controller.loadingSubscriptionVoices || dialog.controller.subscriptionVoicesError)
                    Layout.fillWidth: true
                    text: dialog.controller.loadingSubscriptionVoices ? qsTr("Loading OpenAI voices…") : qsTr("OpenAI voice catalog unavailable")
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontMeta
                    wrapMode: Text.WordWrap
                }
                EchoComboBox {
                    id:modelPicker; objectName:"soundMaterialModel"; visible:dialog.soundMaterial; Layout.fillWidth:true
                    textRole:"title"; model:dialog.soundModels; enabled:!dialog.busy
                    Accessible.name:qsTr("Sound type")
                    onCurrentIndexChanged: if (dialog.draftModelChoice) dialog.switchDraft(dialog.soundModels[Math.max(0,currentIndex)].choice)
                }
                RowLayout {
                    visible: dialog.soundMaterial; Layout.fillWidth: true
                    EchoComboBox {
                        id: preset; objectName: "soundMaterialPreset"; Layout.fillWidth: true; enabled: !dialog.busy
                        textRole: "title"
                        model: dialog.musicMode ? [
                            {title:qsTr("Choose a starting point…"),prompt:"",ambience:false},
                            {title:qsTr("Soft piano background"),prompt:qsTr("Soft sparse piano notes, gentle reflective instrumental background, warm intimate room, no vocals or percussion."),ambience:false},
                            {title:qsTr("Ambient synth pad"),prompt:qsTr("A warm slowly evolving ambient synthesizer pad, calm spacious instrumental texture, no vocals or drums."),ambience:false},
                            {title:qsTr("Light acoustic guitar"),prompt:qsTr("Gentle fingerpicked acoustic guitar, simple warm instrumental background, relaxed tempo, no vocals or percussion."),ambience:false}
                        ] : [
                            {title:qsTr("Choose a starting point…"),prompt:"",ambience:false},
                            {title:qsTr("Rain outside a window"),prompt:qsTr("Gentle rain outside a closed window, soft steady patter, distant outdoor ambience, no speech or music."),ambience:true},
                            {title:qsTr("Quiet room"),prompt:qsTr("A quiet room with soft air ventilation, subtle steady room tone, no speech or music."),ambience:true},
                            {title:qsTr("Footsteps on gravel"),prompt:qsTr("Slow footsteps on a gravel path, distinct close crunches, natural outdoor sound, no speech or music."),ambience:false},
                            {title:qsTr("A wooden door closing"),prompt:qsTr("A wooden door slowly closes with a soft creak and a single gentle latch click, no speech or music."),ambience:false},
                            {title:qsTr("Distant traffic"),prompt:qsTr("Distant road traffic heard from a quiet park, occasional cars passing, soft continuous background, no speech or music."),ambience:true}
                        ]
                        onActivated: if (currentIndex>0) { input.text=model[currentIndex].prompt; ambience.checked=model[currentIndex].ambience; }
                    }
                    Text { text:qsTr("Seconds"); color:Theme.textSecondary; font.pixelSize:Theme.fontBody }
                    EchoValueSpinBox { id:duration; objectName:"soundMaterialDuration"; from:1; to:30; value:10; enabled:!dialog.busy; Accessible.name:qsTr("Duration in seconds"); onValueChanged: if (contentItem) contentItem.text=displayText }
                }
                ScrollView {
                    Layout.fillWidth: true; Layout.preferredHeight: 120; Layout.minimumHeight: 120
                    clip: true
                    TextArea {
                        id: input; objectName: dialog.soundMaterial ? "soundMaterialPrompt" : "narrationText"
                        readOnly: dialog.busy
                        placeholderText: dialog.soundMaterial ? (dialog.musicMode ? qsTr("Describe the instruments, mood and pace in Chinese or English…") : qsTr("Describe the sound in Chinese or English, including its setting and distance…")) : qsTr("What would you like to add?")
                        onTextChanged: if (preset && preset.currentIndex>0 && text!==preset.model[preset.currentIndex].prompt) preset.currentIndex=0
                        color: Theme.textPrimary; placeholderTextColor: Theme.textMuted; selectionColor: Theme.accent
                        font.pixelSize: Theme.fontBody; wrapMode: TextEdit.Wrap
                        padding: 12; selectByMouse: true
                        background: Rectangle { color: Theme.control; radius: 8; border.color: input.activeFocus ? Theme.accent : Theme.border }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Text { Layout.fillWidth: true; text: qsTr("%1 / 500 characters").arg(dialog.characterCount); color: dialog.characterCount>500 ? Theme.warningText : Theme.textMuted; font.pixelSize: Theme.fontMeta }
                    Text { text: dialog.subscriptionSelected ? qsTr("OpenAI Sound · subscription") : dialog.soundMaterial ? qsTr("Local models · Chinese / English") : qsTr("Local model · Mandarin voice"); color: Theme.textMuted; font.pixelSize: Theme.fontMeta }
                }
                Text {
                    Layout.fillWidth: true; visible: !!dialog.receipt && (input.text.trim()!==dialog.receipt.input_text || (dialog.soundMaterial && (dialog.generationModel!==(dialog.receipt.request.model_choice || "stable_audio_3_small_sfx") || duration.value!==dialog.receipt.request.duration_seconds || (!dialog.musicMode && ambience.checked!==(dialog.receipt.material_category==="ambience")))))
                    text: dialog.soundMaterial ? qsTr("Changes apply to the next candidate. Keeping uses the selected audio and its settings.") : qsTr("Text changes apply to the next candidate. Keeping uses the selected audio.")
                    wrapMode: Text.WordWrap; color: Theme.textSecondary; font.pixelSize: Theme.fontMeta
                }
                EchoCheckBox { id:ambience; objectName:"soundMaterialAmbience"; visible:dialog.soundMaterial && !dialog.musicMode; enabled:!dialog.busy; text:qsTr("Use as background ambience") }
                Rectangle {
                    visible: !dialog.soundMaterial
                    Layout.fillWidth: true; implicitHeight: reminder.implicitHeight+20; radius: 8; color: Theme.warningSurface
                    Text { id: reminder; anchors.fill: parent; anchors.margins: 10; text: qsTr("This is an added narration, not recorded dialogue. Its generation label and model record stay with the accepted source."); color: Theme.warningText; font.pixelSize: Theme.fontMeta; wrapMode: Text.WordWrap }
                }
                Rectangle {
                    Layout.fillWidth: true; implicitHeight: candidatesColumn.implicitHeight+24
                    color: Theme.controlQuiet; radius: 8; border.color: Theme.border
                    ColumnLayout {
                        id: candidatesColumn; anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 12; spacing: 8
                        Text {
                            Layout.fillWidth: true; visible: !dialog.hasCandidates
                            text: qsTr("Your previews will appear here")
                            color: Theme.textPrimary; font.pixelSize: Theme.fontBody; font.weight: Font.Medium
                        }
                        Text {
                            Layout.fillWidth: true; visible: !dialog.hasCandidates; wrapMode: Text.WordWrap
                            text: qsTr("Generate up to three candidates, compare them, then keep one.")
                            color: Theme.textSecondary; font.pixelSize: Theme.fontMeta
                        }
                        RowLayout {
                            visible: dialog.hasCandidates; Layout.fillWidth: true; spacing: 8
                            Repeater {
                                model: dialog.controller.candidates
                                EchoButton {
                                    required property var modelData
                                    required property int index
                                    objectName: dialog.controlPrefix+"Candidate"+index
                                    compact: true
                                    ghost: true
                                    selected: modelData.id===dialog.selectedCandidateId
                                    text: dialog.heardCandidates[modelData.id] ? qsTr("Candidate %1 · Heard").arg(index+1) : qsTr("Candidate %1").arg(index+1)
                                    enabled: !dialog.busy
                                    onClicked: dialog.controller.selectCandidate(modelData.id)
                                    ToolTip.visible: hovered; ToolTip.text: modelData.text; ToolTip.delay: 500
                                }
                            }
                            Item { Layout.fillWidth: true }
                            Text { text: qsTr("%1 / 3").arg(dialog.controller.candidates.length); color: Theme.textMuted; font.pixelSize: Theme.fontMeta }
                        }
                        RowLayout {
                            visible: !!dialog.receipt; Layout.fillWidth: true
                            EchoIconButton {
                                objectName: dialog.controlPrefix+"Preview"
                                source: dialog.previewOwned&&candidatePlayer.playing ? "qrc:/EchoDesktop/icons/pause.svg" : "qrc:/EchoDesktop/icons/play.svg"
                                toolTipText: dialog.previewOwned&&candidatePlayer.playing ? qsTr("Pause preview") : qsTr("Play preview"); enabled: !dialog.busy
                                onClicked: dialog.auditionPreview()
                            }
                            EchoParameterSlider {
                                objectName: dialog.controlPrefix+"Progress"; Layout.fillWidth: true
                                from: 0; to: Math.max(1,dialog.previewOwned?candidatePlayer.duration:0); value: dialog.previewOwned?candidatePlayer.position:0
                                maximumTrackWidth: 600; valueWidth: 86; fillFromMinimum: true
                                valueText: dialog.timeLabel(dialog.previewOwned?candidatePlayer.position:0)+" / "+dialog.timeLabel(dialog.receipt ? dialog.receipt.duration_millis : 0)
                                accessibleName: qsTr("Preview position"); enabled: !dialog.busy && dialog.previewOwned && candidatePlayer.active
                                onEdited: value => candidatePlayer.seek(Math.round(value))
                            }
                            EchoIconButton {
                                objectName: dialog.controlPrefix + "Remove"
                                source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                                toolTipText: qsTr("Remove candidate")
                                focusPolicy: Qt.TabFocus
                                enabled: !dialog.busy
                                onClicked: {
                                    dialog.stopPreview();
                                    dialog.controller.removeSelected();
                                    input.forceActiveFocus();
                                }
                            }
                        }
                        Text {
                            Layout.fillWidth: true; visible: !!dialog.receipt
                            text: dialog.modelName(); elide: Text.ElideMiddle; color: Theme.textMuted; font.pixelSize: Theme.fontMeta
                            ToolTip.visible: modelHover.hovered && dialog.soundMaterial; ToolTip.delay: 500
                            ToolTip.text: dialog.receipt && dialog.soundMaterial ? qsTr("Seed %1").arg(String(dialog.receipt.request.seed)) : ""
                            HoverHandler { id: modelHover }
                        }
                        Text {
                            Layout.fillWidth: true; visible: dialog.hasCandidates; wrapMode: Text.WordWrap
                            text: qsTr("Closing discards previews you have not kept.")
                            color: Theme.textMuted; font.pixelSize: Theme.fontMeta
                        }
                    }
                }
                Text {
                    Layout.fillWidth: true; wrapMode: Text.WordWrap
                    text: dialog.privateProject || dialog.targetAssembly ? qsTr("Kept with this project. Add it to a track when you are ready.") : qsTr("Kept in Materials. You can add it to a project later.")
                    color: Theme.textSecondary; font.pixelSize: Theme.fontMeta
                }
                EchoCheckBox { id: collect; objectName: dialog.controlPrefix+"CollectGlobally"; visible: !dialog.privateProject && !!dialog.targetAssembly; enabled: !dialog.busy; text: qsTr("Also collect in Materials") }
            }
        }
        Text { Layout.fillWidth: true; visible: !!dialog.controller.errorText || !!dialog.playbackError; text: dialog.controller.errorText || dialog.playbackError; color: Theme.warningText; font.pixelSize: Theme.fontBody; wrapMode: Text.WordWrap }
        RowLayout {
            Layout.fillWidth: true
            BusyIndicator { running: dialog.busy; visible: running; implicitWidth: 24; implicitHeight: 24 }
            Text { Layout.fillWidth: true; text: dialog.controller.accepting ? qsTr("Saving material…") : dialog.controller.stopping ? qsTr("Stopping… The submitted task may finish; its result will be discarded.") : dialog.controller.preparing ? qsTr("Preparing your sound description locally…") : dialog.controller.running ? qsTr("Generating locally…") : dialog.controller.candidates.length>=3 ? qsTr("Three previews ready. Remove one to generate another.") : dialog.receipt && !dialog.reviewed ? qsTr("Listen before keeping this candidate.") : ""; color: Theme.textMuted; font.pixelSize: Theme.fontMeta; wrapMode: Text.WordWrap }
        }
        RowLayout {
            Layout.fillWidth: true
            EchoButton {
                objectName: dialog.controlPrefix+"Close"
                text: dialog.hasCandidates || dialog.controller.running ? qsTr("Discard and close") : qsTr("Close")
                ghost: true; enabled: !dialog.controller.accepting; onClicked: dialog.close()
                ToolTip.visible: hovered && dialog.controller.running; ToolTip.delay: 500
                ToolTip.text: qsTr("The current generation may finish. Its result will be discarded.")
            }
            Item { Layout.fillWidth: true }
            EchoButton {
                objectName: dialog.controlPrefix+"Generate"
                Layout.minimumWidth: 150
                text: dialog.controller.running ? qsTr("Stop") : dialog.controller.candidates.length ? qsTr("Generate another") : qsTr("Generate preview")
                enabled: dialog.controller.running ? !dialog.controller.stopping : !dialog.busy && dialog.durationValid && (!dialog.voiceNeeded || !!dialog.selectedVoiceId && !dialog.controller.loadingSubscriptionVoices) && dialog.characterCount>0 && dialog.characterCount<=500 && dialog.controller.candidates.length<3
                ghost: !!dialog.receipt
                onClicked: dialog.generatePreview()
            }
            EchoButton {
                objectName: dialog.controlPrefix+"Accept"
                visible: !!dialog.receipt; text: dialog.privateProject || dialog.targetAssembly ? qsTr("Keep in project") : qsTr("Keep in Materials")
                enabled: !dialog.busy && dialog.reviewed && !dialog.playbackError
                onClicked: dialog.keepPreview()
            }
        }
    }
}
