use super::*;
use crate::timeline_plan::Operation;
use echo_domain::{
    AssemblyClip, AssemblyMaster, AssemblyTrack, AssemblyTrackId, FadeCurve, SoundAssemblyId,
};

#[test]
fn trim_denoise_gain_and_sound_form_one_new_timeline() {
    let original = AssetId::new();
    let enhanced = AssetId::new();
    let effect = AssetId::new();
    let clip = AssemblyClip::new(
        AssemblyClipId::new(),
        original,
        5,
        500,
        8500,
        1000,
        -100,
        0,
        0,
        0,
        FadeCurve::Linear,
        FadeCurve::Linear,
        false,
    )
    .unwrap();
    let track_id = AssemblyTrackId::new();
    let track = AssemblyTrack::new(
        track_id,
        "Source".into(),
        0,
        0,
        false,
        false,
        vec![clip.clone()],
    )
    .unwrap();
    let project = SoundAssemblyId::new();
    let document = SoundAssembly::new(
        project,
        "Test".into(),
        AssemblyMaster::standard(),
        vec![track],
    )
    .unwrap();
    let plan = Plan {
        start_ms: 1000,
        end_ms: 9000,
        operations: vec![
            Operation::Trim {
                start_ms: 2200,
                end_ms: 6000,
            },
            Operation::Denoise,
            Operation::Gain {
                delta_centibels: 250,
            },
            Operation::GenerateSound {
                prompt: "Soft sweep".into(),
                duration_seconds: 2,
                ambience: false,
            },
            Operation::PlaceSound {
                start_ms: 6500,
                track_id: None,
            },
        ],
    };
    let compiled = plan.compile().unwrap();
    let target = Target {
        project_id: project,
        revision_id: 8,
        track_id,
        clip_id: clip.id(),
        start_ms: 1000,
        end_ms: 9000,
    };
    let raw = serde_json::to_string(&Request {
        kind: "denoise".into(),
        asset_id: original,
        adjustment_revision: 5,
        start_ms: 500,
        end_ms: 8500,
        target: Some(target),
    })
    .unwrap();
    let pinned = pinned_request(&raw, &plan, &compiled).unwrap();
    assert_eq!((pinned.start_ms, pinned.end_ms), (1700, 5500));
    let (changed, ids) = arrange(
        document.clone(),
        pinned.target.unwrap(),
        &compiled,
        Some(enhanced),
        Some(effect),
        "Effects",
        None,
    )
    .unwrap();
    assert_eq!(ids.len(), 2);
    let main = &changed.tracks()[0].clips()[0];
    assert_eq!(main.asset_id(), enhanced);
    assert_eq!(
        (
            main.timeline_start_millis(),
            main.duration_millis(),
            main.gain_centibels()
        ),
        (2200, 3800, 150)
    );
    let inserted = &changed.tracks()[1].clips()[0];
    assert_eq!(inserted.asset_id(), effect);
    assert_eq!(
        (inserted.timeline_start_millis(), inserted.duration_millis()),
        (6500, 2000)
    );
    assert_eq!(document.tracks()[0].clips()[0], clip);
}
