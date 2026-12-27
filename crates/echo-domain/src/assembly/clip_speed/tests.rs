use super::*;
use crate::{AssemblyMaster, AssemblyTrack, AssemblyTrackId, FadeCurve, SoundAssemblyId};

#[test]
fn keeps_clip_placement_and_remaps_fades_and_source_envelope() {
    let clip_id = AssemblyClipId::new();
    let original = AssetId::new();
    let candidate = AssetId::new();
    let clip = AssemblyClip {
        gain_envelope: super::super::GainEnvelope {
            enabled: true,
            points: [(900, 0), (1100, -200), (1900, -600), (2100, 0)]
                .into_iter()
                .map(|(source_millis, gain_centibels)| GainEnvelopePoint {
                    source_millis,
                    gain_centibels,
                })
                .collect(),
        },
        ..AssemblyClip::new(
            clip_id,
            original,
            7,
            1000,
            2000,
            1500,
            -300,
            20,
            100,
            150,
            FadeCurve::Linear,
            FadeCurve::EqualPower,
            false,
        )
        .unwrap()
    };
    let track = AssemblyTrack::new(
        AssemblyTrackId::new(),
        "Voice".into(),
        0,
        0,
        false,
        false,
        vec![clip],
    )
    .unwrap();
    let assembly = SoundAssembly::new(
        SoundAssemblyId::new(),
        "Interview".into(),
        AssemblyMaster::standard(),
        vec![track],
    )
    .unwrap();
    let next = assembly
        .replace_clip_speed(clip_id, candidate, 200)
        .unwrap();
    let clip = &next.tracks()[0].clips()[0];
    assert_eq!(
        (clip.id(), clip.asset_id(), clip.adjustment_revision_id()),
        (clip_id, candidate, 0)
    );
    assert_eq!(
        (clip.timeline_start_millis(), clip.duration_millis()),
        (1500, 500)
    );
    assert_eq!(
        (
            clip.fade_in_millis(),
            clip.fade_out_millis(),
            clip.gain_centibels(),
            clip.pan_percent()
        ),
        (50, 75, -300, 20)
    );
    assert_eq!(
        clip.gain_envelope
            .points
            .iter()
            .map(|p| (p.source_millis, p.gain_centibels))
            .collect::<Vec<_>>(),
        vec![(0, -100), (50, -200), (450, -600), (500, -300)]
    );
    assert_eq!(assembly.tracks()[0].clips()[0].asset_id(), original);
}
