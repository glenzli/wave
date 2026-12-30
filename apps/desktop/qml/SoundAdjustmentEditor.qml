//! Inspector for source adjustments and the insert-effect chain.

pragma ComponentBehavior: Bound

import QtQuick
import EchoDesktop

Item {
    id: inspector

    required property var draft
    required property var meterSource
    required property var analyzer
    required property string sourcePath
    required property string analysisKey
    property bool editingClip: false
    property bool hasTimeSelection: false
    property int selectionStartMillis: 0
    property int selectionEndMillis: 0

    implicitWidth: Theme.editorInspectorWidth

    function analyzeOutput(): void {
        effectsRack.runAnalysis();
    }

    function openEffectCatalog(anchor: Item): void {
        effectsRack.openEffectCatalog(anchor);
    }

    AdvancedEffectsRack {
        id: effectsRack
        anchors.fill: parent
        draft: inspector.draft
        meterSource: inspector.meterSource
        analyzer: inspector.analyzer
        sourcePath: inspector.sourcePath
        analysisKey: inspector.analysisKey
        editingClip: inspector.editingClip
        hasTimeSelection: inspector.hasTimeSelection
        selectionStartMillis: inspector.selectionStartMillis
        selectionEndMillis: inspector.selectionEndMillis
    }
}
