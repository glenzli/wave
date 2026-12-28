use serde_json::{Value, json};

use super::*;
use crate::{
    AssemblyClip, AssemblyClipId, AssemblyMaster, AssemblyTrack, AssemblyTrackId, AssetId,
    FadeCurve, MAX_ASSEMBLY_TRACKS, SoundAssemblyId,
};

fn document() -> SoundAssembly {
    let clip = AssemblyClip::new(
        AssemblyClipId::new(),
        AssetId::new(),
        0,
        0,
        1000,
        0,
        0,
        0,
        0,
        0,
        FadeCurve::Linear,
        FadeCurve::Linear,
        false,
    )
    .unwrap();
    let tracks = (0..MAX_ASSEMBLY_TRACKS)
        .map(|index| {
            AssemblyTrack::new(
                AssemblyTrackId::new(),
                format!("Track {}", index + 1),
                0,
                0,
                false,
                false,
                if index == 0 {
                    vec![clip.clone()]
                } else {
                    vec![]
                },
            )
            .unwrap()
        })
        .collect();
    SoundAssembly::new(
        SoundAssemblyId::new(),
        "Mix".into(),
        AssemblyMaster::standard(),
        tracks,
    )
    .unwrap()
}

#[test]
fn legacy_documents_keep_their_encoding_and_accept_the_new_track_capacity() {
    let original = document();
    let encoded = serde_json::to_string(&original).unwrap();
    assert!(!encoded.contains("buses") && !encoded.contains("inserts"));
    let decoded: SoundAssembly = serde_json::from_str(&encoded).unwrap();
    assert_eq!(decoded.tracks().len(), MAX_ASSEMBLY_TRACKS);
    decoded.validate().unwrap();
    assert_eq!(serde_json::to_string(&decoded).unwrap(), encoded);

    let mut tracks = original.tracks().to_vec();
    tracks.push(
        AssemblyTrack::new(
            AssemblyTrackId::new(),
            "Overflow".into(),
            0,
            0,
            false,
            false,
            vec![],
        )
        .unwrap(),
    );
    assert_eq!(
        SoundAssembly::new(original.id(), "Mix".into(), original.master(), tracks),
        Err(SoundAssemblyError::InvalidTrackCount)
    );
}

#[test]
fn validates_and_round_trips_inserts_bus_assignments_and_post_fader_sends() {
    let bus = Uuid::now_v7();
    let mut value = serde_json::to_value(document()).unwrap();
    value["buses"] = json!([{
        "id": bus, "name": "Room", "gainCentibels": -200,
        "inserts": [{"kind": "reverb", "enabled": true, "mixPercent": 100,
                    "decayMillis": 1800, "preDelayMillis": 20},
                   {"kind": "delay", "enabled": true, "delayMillis": 1200,
                    "feedbackPercent": 50, "mixPercent": 30}]
    }]);
    value["tracks"][0]["inserts"] =
        json!([{"kind": "high_pass", "enabled": true, "cutoffHertz": 85}]);
    value["tracks"][0]["sends"] = json!([{"busId": bus, "gainCentibels": -1200}]);
    value["tracks"][1]["outputBusId"] = json!(bus);
    let parse = |value: Value| serde_json::from_value::<SoundAssembly>(value).unwrap();
    let original = parse(value.clone());
    original.validate().unwrap();
    assert_eq!(parse(serde_json::to_value(&original).unwrap()), original);
    assert_eq!(original.buses()[0].id, bus);

    let mut duplicate = value.clone();
    duplicate["tracks"][0]["sends"] = json!([
        {"busId": bus, "gainCentibels": -1200},
        {"busId": bus, "gainCentibels": -800}
    ]);
    let mut twice = value.clone();
    twice["tracks"][0]["outputBusId"] = json!(bus);
    let mut missing = value.clone();
    missing["buses"] = json!([]);
    let mut invalid_insert = value.clone();
    invalid_insert["tracks"][0]["inserts"][0]["cutoffHertz"] = json!(1000);
    let mut invalid_delay = value;
    invalid_delay["buses"][0]["inserts"][1]["feedbackPercent"] = json!(91);
    for invalid in [duplicate, twice, missing, invalid_insert, invalid_delay] {
        assert_eq!(
            parse(invalid).validate(),
            Err(SoundAssemblyError::InvalidMixer)
        );
    }
}
