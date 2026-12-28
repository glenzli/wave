import QtQuick

// Owns the range-relative transport for a pair of mixes.
Item {
    id: audition
    visible: false
    required property var renderer
    required property var transport
    property var editedRanges: []
    property string pendingRole: ""
    property string playingRole: ""
    property string firstRole: ""
    property string switchingRole: ""
    property int windowStart: -1
    property int offsetMillis: 0
    property int activeStartMillis: 0
    readonly property int elapsedMillis: playingRole && transport.active
        ? Math.max(offsetMillis, transport.position) : offsetMillis
    readonly property int timelineMillis: Math.max(0, windowStart) + elapsedMillis
    readonly property bool preparing: !!pendingRole || (!!playingRole && renderer.preparingPlayback)
    signal failed(string message)
    signal impactMeasured(var impact)

    function release() {
        const owned = !!firstRole;
        windowStart = -1;
        firstRole = "";
        pendingRole = "";
        playingRole = "";
        switchingRole = "";
        activeStartMillis = 0;
        if (owned) renderer.closeHandoffPreview();
    }

    function stop() {
        release();
        offsetMillis = 0;
    }

    function seek(millis) {
        offsetMillis = millis;
        activeStartMillis = millis;
        if (playingRole && transport.active) transport.seek(millis);
    }

    function switchWhenReady() {
        if (!pendingRole || !playingRole || switchingRole) return;
        if (pendingRole === playingRole) {
            pendingRole = "";
            return;
        }
        switchingRole = pendingRole;
        if (!renderer.switchHandoffPreview(switchingRole !== firstRole)) {
            pendingRole = "";
            switchingRole = "";
            failed(qsTr("This mix could not be played."));
        }
    }

    function play(role, original, candidate, start, originalEnd, candidateEnd, timelineCursor, keepWindowHistory) {
        const isCandidate = role === "candidate";
        const end = isCandidate ? candidateEnd : originalEnd;
        const elapsed = windowStart === start ? elapsedMillis : Math.round(timelineCursor - start);
        if (switchingRole && (role === playingRole || role === pendingRole)) {
            pendingRole = playingRole;
            transport.cancelAssemblySwitch();
            return;
        }
        const stopHere = pendingRole === role || playingRole === role;
        if (!stopHere && playingRole && transport.active && windowStart === start) {
            pendingRole = role;
            switchWhenReady();
            return;
        }
        release();
        windowStart = start;
        offsetMillis = elapsed >= 0 && start + elapsed < end ? elapsed : 0;
        if (stopHere) return;
        firstRole = role;
        pendingRole = role;
        const alternateEnd = isCandidate ? originalEnd : candidateEnd;
        renderer.prepareHandoffPreview(isCandidate ? candidate : original,
            alternateEnd > start ? (isCandidate ? original : candidate) : {},
            start, end, alternateEnd, start + offsetMillis, editedRanges, keepWindowHistory === true);
    }

    Connections {
        target: audition.renderer
        function onPreviewImpactMeasured(impact) {
            if (audition.firstRole && audition.editedRanges.length)
                audition.impactMeasured(impact);
        }
        function onStateChanged() {
            if (!audition.firstRole) return;
            if (!audition.renderer.running && audition.renderer.errorText) {
                const message = audition.renderer.errorText;
                audition.release();
                audition.failed(message);
                return;
            }
            if (audition.playingRole || !audition.pendingRole) return;
            if (audition.renderer.running && !audition.renderer.preparingPlayback) return;
            const role = audition.pendingRole;
            audition.pendingRole = "";
            audition.transport.armFirstDeviceReadTiming();
            if (!audition.renderer.hasPreview || audition.renderer.errorText
                || !audition.renderer.playPreview(audition.offsetMillis)) {
                audition.failed(audition.renderer.errorText || qsTr("This mix could not be played."));
                return;
            }
            audition.activeStartMillis = audition.offsetMillis;
            audition.playingRole = role;
        }
    }

    Connections {
        target: audition.transport
        function onAssemblySwitchFinished(switched, failed, positionMillis) {
            const role = audition.switchingRole;
            if (!role) return;
            audition.switchingRole = "";
            if (switched) {
                audition.activeStartMillis = positionMillis;
                audition.playingRole = role;
            }
            if (failed) {
                audition.pendingRole = "";
                audition.failed(qsTr("This mix could not be played."));
                return;
            }
            // A seek cancels the old alignment. Retry once after any queued cue changes.
            if (!switched && audition.pendingRole !== audition.playingRole)
                Qt.callLater(audition.switchWhenReady);
            else
                audition.switchWhenReady();
        }
        function onStateChanged() {
            if (audition.playingRole && !audition.transport.active) {
                const error = audition.transport.errorText;
                audition.playingRole = "";
                audition.switchingRole = "";
                audition.pendingRole = "";
                audition.offsetMillis = 0;
                Qt.callLater(() => {
                    if (audition.firstRole && !audition.playingRole && !audition.pendingRole)
                        audition.release();
                });
                if (error) audition.failed(error);
            }
        }
    }
}
