//! Full-mix cache verification inside the native dialogue review.
import QtQuick

Item {
    id: smoke
    required property var review
    required property var workspace
    property var facts: ({})
    property int stage: 0
    property int acceptedIndex: -1
    property int otherIndex: -1
    property var firstImpact: null
    property var secondImpact: null
    property int scans: 0
    property real started: 0
    property int changedIndex: 0
    property var changedInputs: null
    property var changedImpact: null
    property bool acceptingProbe: false
    readonly property var changedKinds: ["project_revision", "bus_mix", "source_revision"]

    function require(condition, message) {
        if (!condition)
            throw new Error(message);
    }

    function boundaries(impact) {
        return JSON.stringify([impact.window_start_frame, impact.window_end_frame, impact.outside_frames,
            impact.outside, impact.tail_cue_frame]);
    }

    function restore(name, expected, change) {
        const previousScans = waveProposalImpact.startedHandoffImpactScans();
        const start = Date.now();
        require(change() !== false, "could not return to a measured selection");
        const restored = review.mixImpact;
        require(restored && restored.project_wide && restored.measurement_id === expected.measurement_id
            && boundaries(restored) === boundaries(expected) && review.mixImpactText().length > 0,
            "the review did not restore the exact measured tail");
        require(!waveProposalImpact.running && !review.measuringFullImpact
            && waveProposalImpact.startedHandoffImpactScans() === previousScans, "a cache hit started a scan");
        facts.restorations.push({context: name, elapsed_ms: Date.now() - start, duplicate_scans: 0});
    }

    function startOtherSelection() {
        review.setIncluded(otherIndex, true);
        require(review.batchAudition && !review.mixImpact, "the changed group reused an earlier result");
        scans = waveProposalImpact.startedHandoffImpactScans();
        review.measureFullImpact();
        require(review.measuringFullImpact && waveProposalImpact.running, "the changed group did not start measuring");
    }

    function begin() {
        firstImpact = review.mixImpact;
        require(firstImpact && firstImpact.measurement_id, "no reusable full result was recorded");
        acceptedIndex = review.clipRows.findIndex(row => row.included);
        otherIndex = review.clipRows.findIndex(row => !row.included && !row.error);
        require(review.includedClips.length === 1 && otherIndex >= 0, "the fixture needs a distinct checked group");
        facts = {original_receipt: firstImpact.measurement_id, restorations: [], input_changes: []};
        restore("individual", firstImpact, () => review.focusClip(acceptedIndex));
        restore("checked_group", firstImpact, () => review.previewIncludedDialogue());
        startOtherSelection();
        stage = 1;
    }

    function changedMix(kind, source) {
        const mix = workspace.copyAssembly(source);
        if (kind === "project_revision") {
            ++mix.revisionId;
            mix.master.gainCentibels -= 25;
        } else if (kind === "bus_mix") {
            mix.buses.find(bus => bus.name === "Dialogue").gainCentibels -= 25;
        } else {
            const path = review.savedMix.clipSources[0].path;
            mix.clipSources = mix.clipSources.map(pin => pin.path === path
                ? Object.assign({}, pin, {adjustmentRevisionId: Number(pin.adjustmentRevisionId) + 10000,
                    gainCentibels: Number(pin.gainCentibels) + 35}) : pin);
        }
        return mix;
    }

    function beginChangedInput() {
        const kind = changedKinds[changedIndex];
        changedInputs = [changedMix(kind, review.savedMix), changedMix(kind, review.details.proposed_mix),
            review.mixImpactEdits, review.mixEndMillis];
        require(!waveProposalImpact.cachedHandoffImpact(...changedInputs).project_wide,
            "a changed project input already had a full result");
        acceptingProbe = true;
        changedImpact = null;
        scans = waveProposalImpact.startedHandoffImpactScans();
        started = Date.now();
        waveProposalImpact.measureHandoffImpact(...changedInputs);
        require(waveProposalImpact.running, "the changed project input reused an earlier measurement");
    }

    Connections {
        target: waveProposalImpact
        function onPreviewImpactMeasured(impact): void {
            if (smoke.acceptingProbe)
                smoke.changedImpact = impact;
        }
    }

    function advance() {
        switch (stage) {
        case 1:
            require(review.measuringFullImpact, "the cancellation probe completed prematurely");
            if (waveProposalImpact.startedHandoffImpactScans() === scans)
                return false;
            const lateScan = waveProposalImpact.startedHandoffImpactScans();
            restore("superseded_group", firstImpact, () => review.setIncluded(otherIndex, false));
            facts.superseded_scan = lateScan;
            started = Date.now();
            stage = 2;
            return false;
        case 2:
            if (Date.now() - started < 300)
                return false;
            require(review.mixImpact.measurement_id === firstImpact.measurement_id
                && waveProposalImpact.startedHandoffImpactScans() === facts.superseded_scan,
                "late results replaced the restored group");
            startOtherSelection();
            stage = 3;
            return false;
        case 3:
            if (review.measuringFullImpact)
                return false;
            secondImpact = review.mixImpact;
            require(secondImpact && secondImpact.project_wide && secondImpact.measurement_id
                && secondImpact.measurement_id !== firstImpact.measurement_id
                && waveProposalImpact.startedHandoffImpactScans() === scans + 1,
                "the canceled group did not receive a fresh full measurement");
            facts.second_group_scan_ms = secondImpact.scan_ms;
            restore("individual_after_batch", firstImpact, () => review.focusClip(acceptedIndex));
            restore("same_two_checked", secondImpact, () => review.previewIncludedDialogue());
            restore("same_one_checked", firstImpact, () => review.setIncluded(otherIndex, false));
            beginChangedInput();
            stage = 4;
            return false;
        case 4:
            require(!waveProposalImpact.errorText, waveProposalImpact.errorText);
            if (waveProposalImpact.running || !changedImpact)
                return false;
            require(changedImpact.project_wide && changedImpact.measurement_id
                && changedImpact.measurement_id !== firstImpact.measurement_id
                && waveProposalImpact.startedHandoffImpactScans() === scans + 1,
                "a changed input did not produce exactly one new full scan");
            const recorded = waveProposalImpact.cachedHandoffImpact(...changedInputs);
            require(recorded.measurement_id === changedImpact.measurement_id
                && review.mixImpact.measurement_id === firstImpact.measurement_id,
                "a changed input mixed with the active review result");
            facts.input_changes.push({kind: changedKinds[changedIndex], elapsed_ms: Date.now() - started,
                scan_ms: changedImpact.scan_ms, new_scans: 1});
            acceptingProbe = false;
            if (++changedIndex < changedKinds.length) {
                beginChangedInput();
                return false;
            }
            return true;
        }
        return false;
    }
}
