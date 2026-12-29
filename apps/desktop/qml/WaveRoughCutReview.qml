//! Audition and approve editorial removals on a saved whole-project timeline.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import EchoDesktop
import "Timecode.js" as Timecode
import "WaveRoughCut.js" as RoughCut

Popup {
    id: review
    objectName: "waveRoughCutReview"
    required property var shell
    required property var workspace
    property Item dockAnchor: null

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
    property int musicCueMillis: 0
    property bool heardMusicOriginal: false
    property bool heardMusicCut: false
    readonly property var musicEdit: proposal && proposal.edits.length === 1
        && proposal.edits[0].operation === "music_cut" ? proposal.edits[0] : null
    readonly property bool docked: !!musicEdit && !!dockAnchor && dockAnchor.visible
    readonly property var focusedSourceRange: visible && musicEdit && focusedIndex >= 0 && focusedIndex < rows.length
        ? {start: rows[focusedIndex].edit.start_ms, end: rows[focusedIndex].edit.end_ms} : null
    readonly property var musicJoins: musicEdit ? RoughCut.musicJoins(musicEdit.cuts) : []
    readonly property var musicPlayback: musicAudition
    readonly property var included: rows.filter(row => row.included)
    readonly property bool readyToApply: musicEdit
        ? !!candidate && heardMusicOriginal && heardMusicCut && !musicAudition.switchingRole && !musicAudition.pendingRole
        : included.length > 0 && !pendingRole && included.every(row => row.heardOriginal && row.heardCut)

    parent: docked ? dockAnchor : Overlay.overlay
    x: docked ? 0 : (parent.width - width) / 2
    y: docked ? 0 : (parent.height - height) / 2
    width: docked ? parent.width : Math.min(600, parent.width - 32)
    height: docked ? parent.height : Math.min(implicitHeight, parent.height - 32)
    padding: Theme.spaceLg
    modal: true
    dim: !docked
    focus: true
    closePolicy: Popup.NoAutoClose
    background: Rectangle {
        color: Theme.panelRaised
        border.width: review.docked ? 0 : 1
        border.color: Theme.border
        radius: review.docked ? 0 : Theme.dialogRadius
    }

    function present(id: string, draft: var): bool {
        const music = draft.edits.length === 1 && draft.edits[0].operation === "music_cut";
        if (visible || !draft.edits.length || (!music && !draft.edits.every(edit => edit.operation === "rough_cut"))) return false;
        workspace.stopPlayback();
        exchangeId = id;
        proposal = draft;
        original = workspace.copyAssembly(workspace.document);
        const edits = music ? musicEdit.cuts : draft.edits;
        rows = edits.slice().sort((a, b) => a.start_ms - b.start_ms).map(edit =>
            ({edit: edit, included: true, heardOriginal: false, heardCut: false}));
        if (music) {
            candidate = workspace.roughCutDraft(original, edits, true);
            if (!candidate || workspace.assemblyDuration(candidate) !== musicEdit.target_ms) {
                candidate = null;
                notice = qsTr("The re-cut could not preserve its target duration.");
            } else {
                notice = "";
            }
        } else {
            focusRange(0);
        }
        open();
        return true;
    }

    function stopAudition(): void {
        if (musicEdit) {
            musicAudition.stop();
            return;
        }
        playingRole = "";
        pendingRole = "";
        materialPlayer.stop();
        if (waveProposalMix.running) waveProposalMix.cancel();
    }

    function focusRange(index: int): void {
        if (index < 0 || index >= rows.length || (!musicEdit && index === focusedIndex)) return;
        focusedIndex = index;
        if (musicEdit) {
            workspace.revealTime(rows[index].edit.start_ms);
            seekMusic(Math.max(0, musicJoins[index] - 750));
            return;
        }
        stopAudition();
        candidate = workspace.roughCutDraft(original, [rows[index].edit], false);
        notice = candidate ? "" : qsTr("This cut exceeds a project limit.");
    }

    function seekMusic(millis: int): void {
        musicCueMillis = millis;
        if (musicAudition.windowStart === 0) musicAudition.seek(millis);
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
        if (musicEdit) {
            if (!visible || !candidate) return;
            const side = role === "cut" ? "candidate" : "original";
            if (side === "candidate" && musicAudition.elapsedMillis >= musicEdit.target_ms) {
                musicAudition.stop();
                musicCueMillis = 0;
            }
            notice = "";
            musicAudition.play(side, original, candidate, 0,
                workspace.assemblyDuration(original), musicEdit.target_ms, musicCueMillis);
            return;
        }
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
        const selected = musicEdit ? musicEdit.cuts : included.map(row => row.edit);
        const revision = musicEdit ? candidate : workspace.roughCutDraft(original, selected, false);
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
        musicCueMillis = 0;
        heardMusicOriginal = false;
        heardMusicCut = false;
    }

    WaveHandoffMixAudition {
        id: musicAudition
        renderer: waveProposalMix
        transport: materialPlayer
        onFailed: message => review.notice = message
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
            if (review.visible && review.musicEdit && musicAudition.playingRole
                && !materialPlayer.errorText && materialPlayer.firstDeviceReadWallMillis() > 0
                && materialPlayer.position > musicAudition.activeStartMillis) {
                if (musicAudition.playingRole === "original") review.heardMusicOriginal = true;
                if (musicAudition.playingRole === "candidate") review.heardMusicCut = true;
                return;
            }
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
        Label {
            text: review.musicEdit ? qsTr("Review music re-cut") : qsTr("Review rough cuts")
            color: Theme.textPrimary
            font.pixelSize: Theme.fontTitle
            font.weight: Font.DemiBold
            renderType: Theme.controlTextRenderType
        }
        Label {
            Layout.fillWidth: true
            text: review.musicEdit
                ? qsTr("%1 to %2. Compare both mixes. Select a cut to hear its join.")
                    .arg(Timecode.format(review.workspace.assemblyDuration(review.original)))
                    .arg(Timecode.format(review.musicEdit.target_ms))
                : qsTr("Selected cuts remove time across every track. Audition both versions of each cut you want to apply.")
            wrapMode: Text.WordWrap
            color: Theme.textSecondary
            font.pixelSize: Theme.fontBody
        }
        RowLayout {
            Layout.fillWidth: true
            EchoButton {
                objectName: "roughCutOriginalMix"
                text: review.musicEdit ? "A  " + qsTr("Original mix") : qsTr("Original mix")
                Layout.fillWidth: !!review.musicEdit
                ghost: true
                enabled: !!review.candidate && !review.pendingRole
                selected: (review.musicEdit ? musicAudition.playingRole : review.playingRole) === "original"
                    && materialPlayer.active
                onClicked: review.audition("original")
            }
            EchoButton {
                objectName: "roughCutCandidateMix"
                text: review.musicEdit ? "B  " + qsTr("Re-cut mix") : qsTr("After cut")
                Layout.fillWidth: !!review.musicEdit
                ghost: true
                enabled: !!review.candidate && !review.pendingRole
                selected: (review.musicEdit ? musicAudition.playingRole === "candidate" : review.playingRole === "cut")
                    && materialPlayer.active
                onClicked: review.audition("cut")
            }
        }
        RowLayout {
            Layout.fillWidth: true
            visible: !!review.musicEdit
            Label {
                Layout.fillWidth: true
                text: Timecode.format(musicAudition.firstRole ? musicAudition.timelineMillis : review.musicCueMillis)
                font.family: "Menlo"
                font.pixelSize: Theme.fontBody
                color: Theme.textSecondary
            }
            EchoButton {
                text: qsTr("From start")
                compact: true
                ghost: true
                onClicked: {
                    review.focusedIndex = -1;
                    review.seekMusic(0);
                }
            }
        }
        ScrollView {
            id: cutDetails
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredHeight: Math.min(details.implicitHeight, 350)
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ColumnLayout {
                id: details
                width: cutDetails.availableWidth
                spacing: Theme.spaceSm
                Label {
                    Layout.fillWidth: true
                    visible: !!review.musicEdit && review.musicEdit.keep_bars.length > 0
                    text: review.musicEdit ? qsTr("Protected bars %1").arg(review.musicEdit.keep_bars.join(", ")) : ""
                    wrapMode: Text.WordWrap
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontSection
                }
                Repeater {
                    model: review.rows
                    delegate: ColumnLayout {
                        id: cutRow
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        spacing: 3
                        RowLayout {
                            Layout.fillWidth: true
                            EchoCheckBox {
                                visible: !review.musicEdit
                                checked: cutRow.modelData.included
                                Accessible.name: qsTr("Include this cut")
                                onToggled: review.setIncluded(cutRow.index, checked)
                            }
                            EchoButton {
                                objectName: "roughCutJoin-" + cutRow.index
                                text: review.musicEdit
                                    ? qsTr("Removed bars %1–%2").arg(cutRow.modelData.edit.bars.first_bar).arg(cutRow.modelData.edit.bars.last_bar)
                                    : Timecode.format(cutRow.modelData.edit.start_ms) + " – " + Timecode.format(cutRow.modelData.edit.end_ms)
                                selected: review.focusedIndex === cutRow.index
                                ghost: true
                                onClicked: review.focusRange(cutRow.index)
                            }
                            Label {
                                Layout.fillWidth: true
                                text: !review.musicEdit ? cutRow.modelData.edit.reason : review.musicJoins[cutRow.index] === 0
                                    ? qsTr("New opening") : qsTr("Join at %1").arg(Timecode.format(review.musicJoins[cutRow.index]))
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                color: Theme.textPrimary
                            }
                        }
                        Label {
                            Layout.fillWidth: true
                            visible: !!review.musicEdit
                            text: qsTr("Source %1 – %2").arg(Timecode.format(cutRow.modelData.edit.start_ms))
                                .arg(Timecode.format(cutRow.modelData.edit.end_ms))
                            wrapMode: Text.Wrap
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSection
                        }
                    }
                }
                Label {
                    Layout.fillWidth: true
                    visible: !!review.musicEdit
                    text: review.musicEdit ? review.musicEdit.reason : ""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.textSecondary
                    font.pixelSize: Theme.fontReading
                    lineHeight: 1.35
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: text.length > 0
            text: review.notice || (review.playingRole ? materialPlayer.errorText : "")
            color: Theme.warningText
            wrapMode: Text.Wrap
        }
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            EchoButton {
                objectName: "closeRoughCutReview"
                text: review.docked ? qsTr("Back to conversation") : qsTr("Close")
                ghost: true
                onClicked: review.close()
            }
            EchoButton {
                objectName: "applyRoughCutReview"
                text: review.musicEdit ? qsTr("Apply re-cut") : qsTr("Apply selected cuts")
                enabled: review.readyToApply
                onClicked: review.adopt()
            }
        }
    }
}
