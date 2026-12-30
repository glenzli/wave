//! Arrangement parameter presentation. The workspace retains mutation and undo ownership.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "SoundAssemblyEditing.js" as Editing

Rectangle {
    id: inspector
    objectName: "assemblyClipInspector"
    required property var workspace
    required property var renderController
    required property var waveforms
    readonly property var clipData: workspace.selectedClip
    readonly property var master: workspace.hasDocument ? workspace.document.master : ({})
    readonly property color trackColor: Theme.assemblyTrackColors[Math.max(0,workspace.selectedTrackIndex) % 8]
    readonly property var fadeIcons: [
        "qrc:/EchoDesktop/icons/fade-linear.svg",
        "qrc:/EchoDesktop/icons/fade-smooth.svg",
        "qrc:/EchoDesktop/icons/fade-equal-power.svg"
    ]
    property alias ducking: duckingPanel
    SourceDisclosureDialog { id: disclosure; catalogBackend: typeof backend !== "undefined" ? backend : null }
    color: Theme.panelRaised
    implicitWidth: 280
    enabled: workspace.hasDocument && !workspace.processing

    component Caption: Text {
        color: Theme.textSecondary
        font.pixelSize: Theme.fontSection
        verticalAlignment: Text.AlignVCenter
        Layout.fillWidth: true
        elide: Text.ElideRight
    }
    component Section: ColumnLayout {
        id: section
        required property string title
        default property alias fields: body.data
        property alias headerControls: sectionControls.data
        spacing: 7
        Layout.fillWidth: true
        Rectangle { visible: section.title.length > 0; Layout.fillWidth: true; implicitHeight: 1; color: Theme.border }
        RowLayout {
            visible: section.title.length > 0
            Layout.fillWidth: true
            Layout.topMargin: 3
            Caption { text: section.title; font.weight: Font.DemiBold }
            RowLayout { id: sectionControls }
        }
        ColumnLayout { id: body; Layout.fillWidth: true; spacing: 6 }
    }
    component Choice: EchoComboBox {
        Layout.preferredWidth: 128
        implicitHeight: 26
        font.pixelSize: Theme.fontSection
    }
    component MixSlider: EchoParameterSlider {
        Layout.fillWidth: true
        Layout.preferredHeight: 24
        labelWidth: 38
        valueWidth: 60
        showNeutralMarker: true
        neutralValue: 0
        property bool dragging: false
        signal committed(real result)
        onGestureStarted: dragging=true
        onGestureFinished: { dragging=false; committed(Math.round(value)); }
        onEdited: value => { if (!dragging) committed(Math.round(value)); }
    }

    Item {
        id: header
        anchors.left: parent.left
        anchors.right: parent.right
        height: Theme.workbenchBarHeight

        Text {
            anchors.left: parent.left
            anchors.leftMargin: Theme.spaceMd
            anchors.verticalCenter: parent.verticalCenter
            text: inspector.clipData ? qsTr("Clip inspector") : qsTr("Master output")
            font.pixelSize: Theme.fontBody
            font.weight: Font.DemiBold
            color: Theme.textPrimary
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: 1
            color: Theme.border
        }
    }

    ScrollView {
        id: scroll
        objectName: "assemblyInspectorScroll"
        anchors.top: header.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 12
        clip: true
        contentWidth: availableWidth
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ColumnLayout {
            width: scroll.availableWidth
            spacing: 12
            ColumnLayout {
                visible: inspector.clipData !== null
                Layout.fillWidth: true
                spacing: 6
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 7
                    Rectangle { width: 3; height: 26; radius: 1; color: inspector.trackColor }
                    Text { text: String(workspace.selectedTrackIndex+1).padStart(2,"0"); font.pixelSize: Theme.fontMeta; font.weight: Font.DemiBold; color: inspector.trackColor }
                    Text {
                        objectName: "inspectorSourceTitle"
                        Layout.fillWidth: true
                        text: workspace.sourceName(inspector.clipData)
                        font.pixelSize: Theme.fontSection; font.weight: Font.DemiBold; color: Theme.textPrimary
                        elide: Text.ElideMiddle
                    }
                }
                Text {
                    Layout.fillWidth: true
                    text: inspector.clipData ? (workspace.independentMode ? qsTr("Project source") : inspector.clipData.sourceRole === "material" ? qsTr("Material reference") : qsTr("Memory reference")) + " · " + (inspector.clipData.adjustmentRevisionId > 0 ? qsTr("Source version %1").arg(inspector.clipData.adjustmentRevisionId) : qsTr("Source audio")) : ""
                    font.pixelSize: Theme.fontMeta; color: Theme.textMuted; wrapMode: Text.WordWrap
                }
                Text {
                    visible: workspace.selectionCount > 1
                    Layout.fillWidth: true
                    text: qsTr("%1 clips selected · Parameters below apply to the active clip.").arg(workspace.selectionCount || 1)
                    font.pixelSize: Theme.fontMeta; color: Theme.accent; wrapMode: Text.WordWrap
                }
            }
            ColumnLayout {
                visible: inspector.clipData !== null
                Layout.fillWidth: true
                spacing: 12
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 6
                    Choice {
                        visible: !workspace.independentMode
                        Layout.fillWidth: true
                        model: [qsTr("Memory reference"),qsTr("Material reference")]
                        selectionIndex: inspector.clipData && inspector.clipData.sourceRole === "material" ? 1 : 0
                        onActivated: workspace.setClipValue("sourceRole",currentIndex===1 ? "material" : "memory")
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXs
                        SourceDisclosureBadge {
                            asset: inspector.clipData && workspace.libraryAssets ? workspace.libraryAssets.find(source => source.id === inspector.clipData.assetId) || null : null
                            editable: asset !== null
                            onActivated: disclosure.present(asset, 0, 0)
                        }
                        Item { Layout.fillWidth: true }
                        EchoIconButton {
                            objectName: "editClipSourceButton"
                            source: "qrc:/EchoDesktop/icons/edit.svg"
                            toolTipText: qsTr("Edit this clip’s sound")
                            focusPolicy: Qt.TabFocus
                            onClicked: workspace.openClipEditor()
                        }
                        EchoIconButton {
                            objectName: "inspectorSplit"
                            source: "qrc:/EchoDesktop/icons/scissors.svg"
                            toolTipText: qsTr("Split")
                            focusPolicy: Qt.TabFocus
                            onClicked: workspace.splitSelectedClip()
                        }
                        EchoIconButton {
                            objectName: "clipEffectsButton"
                            source: "qrc:/EchoDesktop/icons/equalizer.svg"
                            toolTipText: qsTr("Clip effects…")
                            focusPolicy: Qt.TabFocus
                            onClicked: workspace.openClipEditor(true)
                        }
                        EchoIconButton {
                            objectName: "inspectorDuplicate"
                            source: "qrc:/EchoDesktop/icons/copy.svg"
                            toolTipText: qsTr("Duplicate")
                            focusPolicy: Qt.TabFocus
                            onClicked: workspace.duplicateSelectedClip()
                        }
                        EchoIconButton {
                            id: clipActions
                            source: "qrc:/EchoDesktop/icons/more-horizontal.svg"
                            toolTipText: qsTr("Clip actions")
                            focusPolicy: Qt.TabFocus
                            selected: clipMenu.opened
                            onClicked: clipMenu.popupBelow(clipActions, true)
                            EchoMenu {
                                id: clipMenu
                                EchoMenuItem { text: qsTr("Track ↑"); enabled: workspace.selectedTrackIndex>0; onTriggered: workspace.moveSelectedClipToTrack(-1) }
                                EchoMenuItem { text: qsTr("Track ↓"); enabled: workspace.selectedTrackIndex>=0 && workspace.selectedTrackIndex<workspace.tracks.length-1; onTriggered: workspace.moveSelectedClipToTrack(1) }
                                EchoMenuSeparator {}
                                EchoMenuItem { text: qsTr("Delete"); destructive: true; icon.source: "qrc:/EchoDesktop/icons/clear-selection.svg"; enabled: workspace.totalClipCount()>1; onTriggered: workspace.deleteSelectedClip() }
                            }
                        }
                    }
                }
                Section {
                    title: qsTr("Timing")
                    EchoButton {
                        objectName: "openClipSpeed"
                        Layout.fillWidth: true
                        visible: workspace.independentMode
                        enabled: workspace.selectionCount === 1 && workspace.waveActionsEnabled
                        text: qsTr("Change clip speed…")
                        onClicked: workspace.clipSpeedRequested()
                    }
                    Repeater {
                        model: [{key:"timelineStartMillis",label:qsTr("Position (s)")},{key:"sourceStartMillis",label:qsTr("Source in (s)")},{key:"sourceEndMillis",label:qsTr("Source out (s)")}]
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true; spacing: 8
                            Caption { text: modelData.label }
                            EchoTimeSpinBox {
                                objectName: "inspector-"+modelData.key
                                Layout.preferredWidth: 128
                                from: modelData.key==="sourceEndMillis" && inspector.clipData ? inspector.clipData.sourceStartMillis+10 : 0
                                to: !inspector.clipData ? 0 : modelData.key==="timelineStartMillis" ? 14400000-Editing.duration(inspector.clipData) : modelData.key==="sourceStartMillis" ? inspector.clipData.sourceEndMillis-10 : workspace.sourceDurationFor(inspector.clipData)
                                value: inspector.clipData ? inspector.clipData[modelData.key] : 0
                                onValueModified: workspace.setClipTiming(modelData.key,value)
                                Accessible.name: modelData.label
                            }
                        }
                    }
                }
                Section {
                    title: qsTr("Mix")
                    MixSlider { label: qsTr("Gain"); accessibleName: qsTr("Clip gain"); from: -2400; to: 1200; stepSize: 50; value: inspector.clipData ? inspector.clipData.gainCentibels : 0; valueText: (value/100).toFixed(1)+" dB"; onCommitted: value => workspace.setClipValue("gainCentibels",value) }
                    MixSlider { label: qsTr("Pan"); accessibleName: qsTr("Clip pan"); from: -100; to: 100; stepSize: 1; value: inspector.clipData ? inspector.clipData.panPercent : 0; valueText: value===0 ? qsTr("Center") : (value<0 ? "L " : "R ")+Math.abs(value); onCommitted: value => workspace.setClipValue("panPercent",value) }
                    RowLayout {
                        Layout.fillWidth: true
                        Caption { text: qsTr("Muted") }
                        EchoSwitch { accessibleName: qsTr("Clip muted"); checked: inspector.clipData !== null && inspector.clipData.muted; onToggled: workspace.setClipValue("muted",checked) }
                    }
                }
                Section {
                    title: qsTr("Fades")
                    Repeater {
                        model: [{time:"fadeInMillis",curve:"fadeInCurve",other:"fadeOutMillis",label:qsTr("Fade in (ms)"),curveLabel:qsTr("Fade-in curve")},{time:"fadeOutMillis",curve:"fadeOutCurve",other:"fadeInMillis",label:qsTr("Fade out (ms)"),curveLabel:qsTr("Fade-out curve")}]
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 6
                            Caption { text: modelData.label }
                            EchoValueSpinBox {
                                objectName: "inspector-" + modelData.time
                                Layout.preferredWidth: 120
                                from: 0
                                to: inspector.clipData ? Editing.duration(inspector.clipData) - inspector.clipData[modelData.other] : 0
                                value: inspector.clipData ? inspector.clipData[modelData.time] : 0
                                onValueModified: workspace.setClipValue(modelData.time, value)
                                Accessible.name: modelData.label
                            }
                            Choice {
                                id: curveChoice
                                objectName: modelData.curve === "fadeInCurve" ? "assemblyFadeInCurve" : "assemblyFadeOutCurve"
                                Layout.preferredWidth: 52
                                popupMinimumWidth: 116
                                model: [qsTr("Linear"), qsTr("Smooth"), qsTr("Equal power")]
                                selectionIndex: inspector.clipData ? workspace.fadeCurveIndex(inspector.clipData[modelData.curve]) : 0
                                onActivated: workspace.setClipValue(modelData.curve, workspace.fadeCurveValue(currentIndex))
                                Accessible.name: modelData.curveLabel
                                Accessible.description: currentText
                                ToolTip.visible: hovered && !popup.visible
                                ToolTip.text: modelData.curveLabel + " · " + currentText
                                ToolTip.delay: 600
                                contentItem: EchoIcon {
                                    source: inspector.fadeIcons[Math.max(0, curveChoice.currentIndex)]
                                    size: 16
                                    mirrored: modelData.curve === "fadeOutCurve"
                                    color: curveChoice.enabled ? Theme.textSecondary : Theme.textDisabled
                                }
                            }
                        }
                    }
                }
                Section {
                    title: qsTr("Volume envelope")
                    headerControls: EchoSwitch {
                        objectName: "inspectorEnvelopeEnabled"
                        accessibleName: qsTr("Envelope enabled")
                        checked: inspector.clipData !== null && !!(inspector.clipData.gainEnvelope || {}).enabled
                        onToggled: workspace.setClipValue("gainEnvelope", {enabled: checked, points: (inspector.clipData.gainEnvelope || {}).points || []})
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXs
                        EchoButton {
                            objectName: "inspectorEditEnvelope"
                            text: qsTr("Edit points")
                            compact: true
                            ghost: true
                            checkable: true
                            checked: workspace.automationEditing
                            selected: checked
                            onToggled: workspace.automationEditing = checked
                        }
                        EchoIconButton {
                            objectName: "inspectorClearEnvelope"
                            source: "qrc:/EchoDesktop/icons/clear-selection.svg"
                            toolTipText: qsTr("Clear envelope")
                            focusPolicy: Qt.TabFocus
                            enabled: inspector.clipData !== null && ((inspector.clipData.gainEnvelope || {}).points || []).length > 0
                            onClicked: workspace.setClipValue("gainEnvelope", {enabled: false, points: []})
                        }
                        Item { Layout.fillWidth: true }
                        EchoButton {
                            id: duckingAction
                            objectName: "inspectorDuckingAction"
                            Layout.fillWidth: true
                            Layout.maximumWidth: implicitWidth
                            text: qsTr("Auto ducking")
                            compact: true
                            ghost: true
                            checkable: true
                            checked: workspace.duckingVisible
                            selected: checked
                            onToggled: workspace.duckingVisible = checked
                            Accessible.name: qsTr("Automatic music ducking")
                            ToolTip.visible: hovered
                            ToolTip.text: Accessible.name
                            ToolTip.delay: 600
                            contentItem: RowLayout {
                                spacing: Theme.spaceXs
                                Text {
                                    Layout.fillWidth: true
                                    text: duckingAction.text
                                    font: duckingAction.font
                                    elide: Text.ElideRight
                                    color: !duckingAction.enabled ? Theme.textDisabled
                                        : duckingAction.checked ? Theme.accentSelectionText : Theme.textSecondary
                                }
                                EchoIcon {
                                    size: 12
                                    source: "qrc:/EchoDesktop/icons/chevron-down.svg"
                                    rotation: duckingAction.checked ? 0 : -90
                                    color: duckingAction.checked ? Theme.accentSelectionText : Theme.textMuted
                                }
                            }
                        }
                    }
                    SoundDuckingPanel {
                        id: duckingPanel
                        visible: workspace.duckingVisible
                        Layout.fillWidth: true
                        document: workspace.document; targetTrackIndex: workspace.selectedTrackIndex
                        assets: workspace.libraryAssets; waveforms: inspector.waveforms; blocked: workspace.processing
                        onApplyRequested: candidates => {
                            workspace.mutate(next => {
                                for (const clip of next.tracks[workspace.selectedTrackIndex].clips) {
                                    const candidate=candidates.find(c=>c.id===clip.id);
                                    if(candidate) clip.gainEnvelope=candidate.envelope;
                                }
                            });
                            workspace.automationEditing=true;
                        }
                    }
                }
            }
            Section {
                title: inspector.clipData ? qsTr("Master output") : ""
                MixSlider { label: qsTr("Gain"); accessibleName: qsTr("Master gain"); from: -2400; to: 1200; stepSize: 50; value: inspector.master.gainCentibels || 0; valueText: (value/100).toFixed(1)+" dB"; onCommitted: value => workspace.setMasterValue("gainCentibels",value) }
                RowLayout {
                    Layout.fillWidth: true
                    Caption { text: qsTr("Limiter") }
                    EchoSwitch { accessibleName: qsTr("Limiter"); checked: !!inspector.master.limiterEnabled; onToggled: workspace.setMasterValue("limiterEnabled",checked) }
                }
                RowLayout {
                    Layout.fillWidth: true; spacing: 8
                    Caption { text: qsTr("Ceiling (dB)") }
                    EchoValueSpinBox {
                        id: ceilingControl
                        objectName: "inspectorMasterCeiling"
                        Layout.preferredWidth: 104
                        from: -600; to: 0
                        enabled: !!inspector.master.limiterEnabled
                        value: inspector.master.limiterCeilingCentibels === undefined ? -100 : inspector.master.limiterCeilingCentibels
                        textFromValue: (value,locale) => Number(value/100).toLocaleString(locale,"f",2)
                        valueFromText: (text,locale) => Math.round(Number.fromLocaleString(locale,text)*100)
                        validator: DoubleValidator { bottom: -6; top: 0; decimals: 2; locale: ceilingControl.locale.name; notation: DoubleValidator.StandardNotation }
                        onValueModified: workspace.setMasterValue("limiterCeilingCentibels",value)
                        Accessible.name: qsTr("Limiter ceiling")
                    }
                }
                Text {
                    Layout.fillWidth: true
                    visible: renderController.hasMixLoudness
                    text: qsTr("Last mix: %1 LUFS · %2 dBTP").arg(renderController.integratedLufs.toFixed(1)).arg(renderController.truePeakDbtp.toFixed(1))
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMeta
                    wrapMode: Text.WordWrap
                }
            }
        }
    }
}
