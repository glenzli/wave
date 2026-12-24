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
