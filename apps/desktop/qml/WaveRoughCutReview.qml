//! Audition and approve editorial removals on a saved whole-project timeline.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop
import "Timecode.js" as Timecode

Popup {
    id: review
    objectName: "waveRoughCutReview"
    required property var shell
    required property var workspace

    property string exchangeId: ""
    property var proposal: null
    property var original: null
    property var candidate: null
    property var rows: []
    property int focusedIndex: -1
    property string pendingRole: ""
    property string playingRole: ""
    property real audibleCueMillis: 0
    property string notice: ""
    readonly property var included: rows.filter(row => row.included)
    readonly property bool readyToApply: included.length > 0 && !pendingRole
        && included.every(row => row.heardOriginal && row.heardCut)

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(600, parent.width - 32)
    padding: Theme.spaceLg
    modal: true
    focus: true
    closePolicy: Popup.NoAutoClose
    background: Rectangle {
        color: Theme.panelRaised
        border.color: Theme.border
        radius: Theme.dialogRadius
    }

    function present(id: string, draft: var): bool {
        if (visible || !draft.edits.length || !draft.edits.every(edit => edit.operation === "rough_cut")) return false;
        workspace.stopPlayback();
        exchangeId = id;
        proposal = draft;
        original = workspace.copyAssembly(workspace.document);
        rows = draft.edits.slice().sort((a, b) => a.start_ms - b.start_ms).map(edit =>
            ({edit: edit, included: true, heardOriginal: false, heardCut: false}));
        focusRange(0);
        open();
        return true;
    }

    function stopAudition(): void {
        playingRole = "";
        pendingRole = "";
        materialPlayer.stop();
        if (waveProposalMix.running) waveProposalMix.cancel();
    }

    function focusRange(index: int): void {
        if (index < 0 || index >= rows.length || index === focusedIndex) return;
        stopAudition();
        focusedIndex = index;
        candidate = workspace.roughCutDraft(original, [rows[index].edit]);
        notice = candidate ? "" : qsTr("This cut exceeds a project limit.");
    }

    function updateRow(index: int, changes: var): void {
        if (index < 0 || index >= rows.length) return;
        const next = rows.slice();
        next[index] = Object.assign({}, next[index], changes);
        rows = next;
    }

    function setIncluded(index: int, checked: bool): void {
        updateRow(index, {included: checked});
    }

    function audition(role: string): void {
        if (!visible || focusedIndex < 0 || !candidate || pendingRole || waveProposalMix.running) return;
        const stop = playingRole === role && materialPlayer.active;
        stopAudition();
        if (stop) return;
        const edit = rows[focusedIndex].edit;
        const revision = role === "original" ? original : candidate;
        const start = Math.max(0, edit.start_ms - 700);
        const end = Math.min(workspace.assemblyDuration(revision),
            (role === "original" ? edit.end_ms : edit.start_ms) + 700);
        if (end <= start) {
            notice = qsTr("There is no audio left to audition at this cut.");
            return;
        }
        audibleCueMillis = Math.min(edit.start_ms - start, Math.max(0, end - start - 100));
        notice = "";
        pendingRole = role;
        waveProposalMix.prepareRangePreview(revision, start, end);
    }

    function adopt(): void {
        if (!readyToApply) return;
        stopAudition();
        if (!shell.assistantProposalIsCurrent(exchangeId, proposal)) {
            notice = qsTr("The project or its cut evidence changed. Ask for a new rough cut.");
            return;
        }
        const selected = included.map(row => row.edit);
        const revision = workspace.roughCutDraft(original, selected);
        if (!revision || !workspace.adoptRoughCut(original, revision)) {
            notice = workspace.errorText || qsTr("The selected cuts could not be applied together.");
            return;
        }
        waveAssistant.resolve(exchangeId, "applied", [], [], selected.map(edit =>
            ({startMs: edit.start_ms, endMs: edit.end_ms})));
        workspace.seekTo(selected[0].start_ms);
        close();
    }

    onClosed: {
        stopAudition();
        rows = [];
        focusedIndex = -1;
        candidate = null;
        original = null;
        proposal = null;
        exchangeId = "";
    }

    Connections {
        target: waveProposalMix
        function onStateChanged(): void {
            if (!review.visible || !review.pendingRole || waveProposalMix.running) return;
            const role = review.pendingRole;
            review.pendingRole = "";
            if (!waveProposalMix.hasPreview || waveProposalMix.errorText) {
                review.notice = waveProposalMix.errorText;
                return;
            }
            review.playingRole = role;
            materialPlayer.armFirstDeviceReadTiming();
            if (!waveProposalMix.playPreview(0)) {
                review.notice = waveProposalMix.errorText;
                review.playingRole = "";
            }
        }
    }

    Connections {
        target: materialPlayer
        function onPositionChanged(): void {
            if (!review.visible || !review.playingRole || review.focusedIndex < 0
                || materialPlayer.errorText || materialPlayer.position <= review.audibleCueMillis
                || materialPlayer.firstDeviceReadWallMillis() <= 0) return;
            const row = review.rows[review.focusedIndex];
            if (review.playingRole === "original" && !row.heardOriginal)
                review.updateRow(review.focusedIndex, {heardOriginal: true});
            if (review.playingRole === "cut" && !row.heardCut)
                review.updateRow(review.focusedIndex, {heardCut: true});
        }
    }

    contentItem: ColumnLayout {
        spacing: Theme.spaceSm
        Label { text: qsTr("Review rough cuts"); color: Theme.textPrimary; font.bold: true }
        Label {
            Layout.fillWidth: true
            text: qsTr("Selected cuts remove time across every track. Audition both versions of each cut you want to apply.")
            wrapMode: Text.WordWrap
            color: Theme.textSecondary
        }
        ListView {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(contentHeight, 280)
            clip: true
            model: review.rows
            delegate: RowLayout {
                required property var modelData
                required property int index
                width: ListView.view.width
                EchoCheckBox {
                    checked: modelData.included
                    Accessible.name: qsTr("Include this cut")
                    onToggled: review.setIncluded(index, checked)
                }
                EchoButton {
                    text: Timecode.format(modelData.edit.start_ms) + " – " + Timecode.format(modelData.edit.end_ms)
                    selected: review.focusedIndex === index
                    onClicked: review.focusRange(index)
                }
                Label {
                    Layout.fillWidth: true
                    text: modelData.edit.reason
                    textFormat: Text.PlainText
                    wrapMode: Text.WordWrap
                    color: Theme.textPrimary
                }
            }
        }
        RowLayout {
            EchoButton {
                text: qsTr("Original mix")
                enabled: !!review.candidate && !review.pendingRole
                selected: review.playingRole === "original" && materialPlayer.active
                onClicked: review.audition("original")
            }
            EchoButton {
                text: qsTr("After cut")
                enabled: !!review.candidate && !review.pendingRole
                selected: review.playingRole === "cut" && materialPlayer.active
                onClicked: review.audition("cut")
            }
            Item { Layout.fillWidth: true }
        }
        Label {
            Layout.fillWidth: true
            visible: text.length > 0
            text: review.notice || (review.playingRole ? materialPlayer.errorText : "")
            color: Theme.warningText
            wrapMode: Text.Wrap
        }
        RowLayout {
            Item { Layout.fillWidth: true }
            EchoButton { text: qsTr("Close"); onClicked: review.close() }
            EchoButton {
                text: qsTr("Apply selected cuts")
                enabled: review.readyToApply
                onClicked: review.adopt()
            }
        }
    }
}
