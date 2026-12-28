use super::*;
use crate::{AssemblyMaster, FadeCurve, SoundAssemblyId};

#[test]
fn separation_retains_other_clips_and_composition_geometry() {
    let original_asset = AssetId::new();
    let vocal = AssetId::new();
    let music = AssetId::new();
    let clip = AssemblyClip::new(
        AssemblyClipId::new(),
        original_asset,
        7,
        1000,
        6000,
        1000,
        -300,
        -15,
        200,
        300,
        FadeCurve::Linear,
        FadeCurve::Smooth,
        false,
    )
    .unwrap();
    let track = AssemblyTrack::new(
        AssemblyTrackId::new(),
        "Voice".into(),
        -200,
        10,
        false,
        true,
        vec![clip.clone()],
    )
    .unwrap();
    let other = AssemblyTrack::new(
        AssemblyTrackId::new(),
        "Other".into(),
        0,
        0,
        false,
        false,
        vec![
            AssemblyClip::new(
                AssemblyClipId::new(),
                AssetId::new(),
                0,
                0,
                8000,
                0,
                0,
                0,
                0,
                0,
                FadeCurve::Linear,
                FadeCurve::Linear,
                false,
            )
            .unwrap(),
        ],
    )
    .unwrap();
    let document = SoundAssembly::new(
        SoundAssemblyId::new(),
        "Test".into(),
        AssemblyMaster::standard(),
        vec![track.clone(), other.clone()],
    )
    .unwrap();
    let target = DubbingPlacement {
        track_id: track.id(),
        clip_id: Some(clip.id()),
        start_ms: 2000,
        end_ms: 4000,
    };
    let result = apply_audio_edit(&document, target, &[vocal, music], "Accompaniment").unwrap();
    assert_eq!(result.document.tracks.len(), 3);
    assert_eq!(result.document.tracks[2], other);
    assert_eq!(
        result.document.duration_millis(),
        document.duration_millis()
    );
    let replaced = result.document.tracks[0]
        .clips
        .iter()
        .find(|c| c.asset_id() == vocal)
        .unwrap();
    let accompaniment = &result.document.tracks[1].clips[0];
    assert_eq!(replaced.timeline_start_millis(), 2000);
    assert_eq!(replaced.duration_millis(), 2000);
    assert_eq!(replaced.gain_centibels(), clip.gain_centibels());
    assert_eq!(accompaniment.timeline_start_millis(), 2000);
    assert_eq!(accompaniment.pan_percent(), clip.pan_percent());
    assert_eq!(
        result.document.tracks[1].gain_centibels(),
        track.gain_centibels()
    );
    assert!(result.document.tracks[1].solo());
    assert!(
        apply_audio_edit(
            &document,
            DubbingPlacement {
                start_ms: 1100,
                ..target
            },
            &[vocal],
            "Accompaniment"
        )
        .is_err()
    );
}

#[test]
fn gain_on_an_interval_keeps_both_original_sides_pinned() {
    let asset = AssetId::new();
    let clip = AssemblyClip::new(
        AssemblyClipId::new(),
        asset,
        9,
        300,
        6300,
        1000,
        0,
        0,
        0,
        0,
        FadeCurve::Linear,
        FadeCurve::Linear,
        false,
    )
    .unwrap();
    let track_id = AssemblyTrackId::new();
    let document = SoundAssembly::new(
        SoundAssemblyId::new(),
        "Test".into(),
        AssemblyMaster::standard(),
        vec![
            AssemblyTrack::new(
                track_id,
                "Source".into(),
                0,
                0,
                false,
                false,
                vec![clip.clone()],
            )
            .unwrap(),
        ],
    )
    .unwrap();
    let revision = document
        .edit_clip_selection(
            DubbingPlacement {
                track_id,
                clip_id: Some(clip.id()),
                start_ms: 2000,
                end_ms: 4000,
            },
            false,
            None,
            Some(-300),
        )
        .unwrap();
    let clips = revision.document.tracks()[0].clips();
    assert_eq!(
        clips
            .iter()
            .map(|c| (
                c.timeline_start_millis(),
                c.duration_millis(),
                c.gain_centibels()
            ))
            .collect::<Vec<_>>(),
        vec![(1000, 1000, 0), (2000, 2000, -300), (4000, 3000, 0)]
    );
    assert!(
        clips
            .iter()
            .all(|c| c.asset_id() == asset && c.adjustment_revision_id() == 9)
    );
}

#[test]
fn generated_replacement_crossfades_only_inside_selection() {
    let original = AssetId::new();
    let generated = AssetId::new();
    let clip = AssemblyClip::new(
        AssemblyClipId::new(),
        original,
        7,
        300,
        6300,
        1000,
        -460,
        -5,
        125,
        180,
        FadeCurve::Smooth,
        FadeCurve::Smooth,
        false,
    )
    .unwrap();
    let track = AssemblyTrack::new(
        AssemblyTrackId::new(),
        "Room tone".into(),
        -190,
        12,
        false,
        false,
        vec![clip.clone()],
    )
    .unwrap();
    let selection = DubbingPlacement {
        track_id: track.id(),
        clip_id: Some(clip.id()),
        start_ms: 2200,
        end_ms: 4600,
    };
    let document = SoundAssembly::new(
        SoundAssemblyId::new(),
        "Original room".into(),
        AssemblyMaster::standard(),
        vec![track],
    )
    .unwrap();
    let result = document
        .replace_sound_material(selection, generated)
        .unwrap();
    assert_eq!(
        document.duration_millis(),
        result.document.duration_millis()
    );
    let changed = &result.document.tracks()[0];
    assert_eq!(changed.gain_centibels(), -190);
    let [left, center, right] = changed.clips() else {
        panic!("expected original sides and one replacement");
    };
    assert_eq!(left.asset_id(), original);
    assert_eq!(left.adjustment_revision_id(), 7);
    assert_eq!(left.timeline_end_millis(), 2215);
    assert_eq!(left.fade_in_millis(), 125);
    assert_eq!(left.fade_out_millis(), 15);
    assert_eq!(right.asset_id(), original);
    assert_eq!(right.adjustment_revision_id(), 7);
    assert_eq!(right.timeline_start_millis(), 4585);
    assert_eq!(right.fade_in_millis(), 15);
    assert_eq!(right.fade_out_millis(), 180);
    assert_eq!(center.id(), result.clip_ids[0]);
    assert_eq!(center.asset_id(), generated);
    assert_eq!(center.timeline_start_millis(), 2200);
    assert_eq!(center.timeline_end_millis(), 4600);
    assert_eq!(center.source_start_millis(), 0);
    assert_eq!(center.source_end_millis(), 2400);
    assert_eq!(center.fade_in_curve, FadeCurve::Linear);
    assert_eq!(center.fade_out_curve, FadeCurve::Linear);
    assert_eq!(center.gain_centibels(), clip.gain_centibels());
    assert_eq!(center.pan_percent(), clip.pan_percent());

    let whole = document
        .replace_sound_material(
            DubbingPlacement {
                start_ms: 1000,
                end_ms: 7000,
                ..selection
            },
            generated,
        )
        .unwrap();
    let [replacement] = whole.document.tracks()[0].clips() else {
        panic!("whole-clip replacement needs no dry side clips");
    };
    assert_eq!(replacement.fade_in_millis(), 125);
    assert_eq!(replacement.fade_out_millis(), 180);
    assert_eq!(replacement.fade_out_curve, FadeCurve::Smooth);
}

#[test]
fn dialogue_gain_joins_the_saved_curve_at_both_internal_cuts() {
    let track_id = AssemblyTrackId::new();
    let asset = AssetId::new();
    let mut clip = AssemblyClip::new(
        AssemblyClipId::new(),
        asset,
        9,
        300,
        6300,
        1000,
        0,
        0,
        0,
        0,
        FadeCurve::Linear,
        FadeCurve::Linear,
        false,
    )
    .unwrap();
    clip.gain_envelope = GainEnvelope {
        enabled: true,
        points: vec![
            GainEnvelopePoint {
                source_millis: 1300,
                gain_centibels: 50,
            },
            GainEnvelopePoint {
                source_millis: 2300,
                gain_centibels: -300,
            },
            GainEnvelopePoint {
                source_millis: 3300,
                gain_centibels: 400,
            },
        ],
    };
    let document = SoundAssembly::new(
        SoundAssemblyId::new(),
        "Interview".into(),
        AssemblyMaster::standard(),
        vec![
            AssemblyTrack::new(
                track_id,
                "Dialogue".into(),
                0,
                0,
                false,
                false,
                vec![clip.clone()],
            )
            .unwrap(),
        ],
    )
    .unwrap();
    let placement = DubbingPlacement {
        track_id,
        clip_id: Some(clip.id()),
        start_ms: 2000,
        end_ms: 4000,
    };
    for replacement in [None, Some(AssetId::new())] {
        let edited = document
            .edit_dialogue_selection(
                placement,
                replacement,
                Some(1100),
                clip.timeline_end_millis(),
            )
            .unwrap();
        let [before, center, after] = edited.document.tracks()[0].clips() else {
            panic!("expected three pieces")
        };
        for outside in [before, after] {
            assert_eq!(outside.asset_id(), asset);
            assert_eq!(outside.adjustment_revision_id(), 9);
            assert_eq!(outside.gain_envelope, clip.gain_envelope);
            assert_eq!(outside.gain_centibels(), 0);
        }
        for (offset, correction) in [
            (0, 0),
            (20, 550),
            (40, 1100),
            (1000, 1100),
            (1960, 1100),
            (1980, 550),
            (2000, 0),
        ] {
            assert_eq!(
                center.gain_centibels()
                    + center
                        .gain_envelope
                        .gain_at(center.source_start_millis() + offset),
                clip.gain_envelope.gain_at(1300 + offset) + correction,
            );
        }
    }

    let pinned_end = clip.timeline_end_millis();
    let right = document
        .edit_dialogue_selection(
            DubbingPlacement {
                start_ms: 4000,
                end_ms: 5000,
                ..placement
            },
            None,
            Some(-350),
            pinned_end,
        )
        .unwrap();
    let both = right
        .document
        .edit_dialogue_selection(placement, None, Some(1100), pinned_end)
        .unwrap();
    let left = &both.document.tracks()[0].clips()[1];
    assert_eq!(left.timeline_end_millis(), 4000);
    assert_eq!(
        left.gain_centibels() + left.gain_envelope.gain_at(3300),
        clip.gain_envelope.gain_at(3300),
        "an adjacent later repair still leaves the earlier transition inside its own range"
    );
}
