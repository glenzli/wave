use super::*;
use crate::{
    AssemblyMarker, AssemblyMarkerId, AssemblyMaster, GainEnvelope, GainEnvelopePoint,
    SoundAssemblyId,
};

fn clip(asset: AssetId, start: u64, source_start: u64, duration: u64) -> AssemblyClip {
    let mut clip = AssemblyClip::new(
        AssemblyClipId::new(),
        asset,
        7,
        source_start,
        source_start + duration,
        start,
        -300,
        22,
        80.min(duration / 2),
        90.min(duration / 2),
        FadeCurve::Smooth,
        FadeCurve::EqualPower,
        false,
    )
    .unwrap();
    clip.gain_envelope = GainEnvelope {
        enabled: true,
        points: vec![
            GainEnvelopePoint {
                source_millis: source_start,
                gain_centibels: -100,
            },
            GainEnvelopePoint {
                source_millis: source_start + duration,
                gain_centibels: -400,
            },
        ],
    };
    clip
}
fn fixture() -> SoundAssembly {
    let tracks = vec![
        AssemblyTrack::new(
            AssemblyTrackId::new(),
            "a".into(),
            -100,
            2,
            false,
            false,
            vec![
                clip(AssetId::new(), 0, 300, 2000),
                clip(AssetId::new(), 2300, 0, 500),
                clip(AssetId::new(), 600, 0, 400),
            ],
        )
        .unwrap(),
        AssemblyTrack::new(
            AssemblyTrackId::new(),
            "b".into(),
            -200,
            3,
            false,
            false,
            vec![
                clip(AssetId::new(), 400, 100, 2000),
                clip(AssetId::new(), 2400, 0, 1000),
            ],
        )
        .unwrap(),
    ];
    SoundAssembly::new(
        SoundAssemblyId::new(),
        "fixture".into(),
        AssemblyMaster::standard(),
        tracks,
    )
    .unwrap()
    .with_markers(vec![
        AssemblyMarker::new(AssemblyMarkerId::new(), "cross".into(), 500, Some(1500)).unwrap(),
        AssemblyMarker::new(AssemblyMarkerId::new(), "after".into(), 1600, None).unwrap(),
    ])
    .unwrap()
}
fn target(a: &SoundAssembly, start: u64, end: u64, clip: bool) -> DubbingPlacement {
    DubbingPlacement {
        track_id: a.tracks[0].id(),
        clip_id: clip.then(|| a.tracks[0].clips[0].id()),
        start_ms: start,
        end_ms: end,
    }
}
#[test]
fn overlay_keeps_every_original_object_and_uses_actual_duration() {
    let a = fixture();
    let voice = AssetId::new();
    let dubbed = dub_assembly(
        &a,
        DubbingMode::Overlay,
        target(&a, 600, 700, false),
        voice,
        2300,
        "Vox",
    )
    .unwrap();
    assert_eq!(&dubbed.document.tracks()[..2], a.tracks());
    assert_eq!(dubbed.document.markers(), a.markers());
    let new = &dubbed.document.tracks()[2].clips()[0];
    assert_eq!(
        (
            new.asset_id(),
            new.timeline_start_millis(),
            new.duration_millis()
        ),
        (voice, 600, 2300)
    );
    assert_eq!(new.source_role(), AssemblySourceRole::Material);
}
#[test]
fn replacement_only_cuts_selected_clip_and_keeps_fixed_timeline() {
    let a = fixture();
    let b = dub_assembly(
        &a,
        DubbingMode::Replace,
        target(&a, 500, 1200, true),
        AssetId::new(),
        400,
        "Vox",
    )
    .unwrap()
    .document;
    let old = &a.tracks()[0].clips()[0];
    let pieces = b.tracks()[0].clips();
    assert_eq!(b.tracks()[1], a.tracks()[1]);
    assert_eq!(pieces[2], a.tracks()[0].clips()[1]);
    assert_eq!(pieces[3], a.tracks()[0].clips()[2]);
    for piece in &pieces[..2] {
        assert_eq!(piece.asset_id(), old.asset_id());
        assert_eq!(piece.adjustment_revision_id(), 7);
        assert_eq!(piece.gain_envelope, old.gain_envelope);
        assert_eq!(piece.gain_centibels(), old.gain_centibels());
    }
    assert_eq!(
        (
            pieces[0].source_start_millis(),
            pieces[0].source_end_millis(),
            pieces[0].timeline_end_millis()
        ),
        (300, 800, 500)
    );
    assert_eq!(
        (
            pieces[1].source_start_millis(),
            pieces[1].source_end_millis(),
            pieces[1].timeline_start_millis()
        ),
        (1500, 2300, 1200)
    );
    assert_eq!(pieces[4].timeline_end_millis(), 900);
    assert_eq!(pieces[0].id(), old.id());
    assert_ne!(pieces[1].id(), old.id());
    assert_eq!(pieces[0].fade_out_millis(), 0);
    assert_eq!(pieces[1].fade_in_millis(), 0);
    assert!(
        dub_assembly(
            &a,
            DubbingMode::Replace,
            target(&a, 500, 1200, true),
            AssetId::new(),
            701,
            "Vox"
        )
        .is_err()
    );
}
#[test]
fn track_replacement_cuts_all_crossing_clips_only_on_that_track() {
    let a = fixture();
    let b = dub_assembly(
        &a,
        DubbingMode::Replace,
        target(&a, 650, 900, false),
        AssetId::new(),
        250,
        "Vox",
    )
    .unwrap()
    .document;
    assert_eq!(b.tracks()[1], a.tracks()[1]);
    let pieces = b.tracks()[0].clips();
    assert_eq!(
        pieces
            .iter()
            .filter(|p| p.adjustment_revision_id() == 7
                && p.timeline_start_millis() < 900
                && p.timeline_end_millis() > 650)
            .count(),
        0
    );
    assert_eq!(pieces.len(), 6);
}
#[test]
fn insert_ripples_every_track_and_shifts_crossing_content_and_markers() {
    let a = fixture();
    let b = dub_assembly(
        &a,
        DubbingMode::Insert,
        target(&a, 800, 800, false),
        AssetId::new(),
        400,
        "Vox",
    )
    .unwrap()
    .document;
    for i in [0, 1] {
        let pieces = b.tracks()[i].clips();
        assert_eq!(pieces[0].timeline_end_millis(), 800);
        assert_eq!(pieces[1].timeline_start_millis(), 1200);
        assert_eq!(
            pieces[0].source_end_millis(),
            pieces[1].source_start_millis()
        );
        assert_eq!(pieces[1].adjustment_revision_id(), 7);
        assert_eq!(
            pieces[2].timeline_start_millis(),
            a.tracks()[i].clips()[1].timeline_start_millis() + 400
        );
    }
    assert_eq!(b.markers()[0].start_millis(), 500);
    assert_eq!(b.markers()[0].end_millis(), Some(1900));
    assert_eq!(b.markers()[1].start_millis(), 2000);
    assert_eq!(b.duration_millis(), a.duration_millis() + 400);
}
#[test]
fn missing_target_and_capacity_do_not_partially_change_the_document() {
    let a = fixture();
    let before = serde_json::to_vec(&a).unwrap();
    let mut selection = target(&a, 0, 10, false);
    selection.track_id = AssemblyTrackId::new();
    assert!(
        dub_assembly(
            &a,
            DubbingMode::Overlay,
            selection,
            AssetId::new(),
            1,
            "Vox"
        )
        .is_err()
    );
    assert!(
        dub_assembly(
            &a,
            DubbingMode::Insert,
            target(&a, 1, 1, false),
            AssetId::new(),
            MAX_ASSEMBLY_DURATION_MILLIS,
            "Vox"
        )
        .is_err()
    );
    assert_eq!(before, serde_json::to_vec(&a).unwrap());
}

#[test]
fn overlay_preserves_existing_solo_mix_and_is_audible() {
    let mut a = fixture();
    a.tracks[0].solo = true;
    let b = dub_assembly(
        &a,
        DubbingMode::Overlay,
        target(&a, 100, 200, false),
        AssetId::new(),
        1000,
        "Vox",
    )
    .unwrap();
    assert_eq!(b.document.tracks()[..2], a.tracks()[..]);
    assert!(b.document.tracks()[2].solo());
}
