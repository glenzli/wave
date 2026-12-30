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
                    "feedbackPercent": 50, "mixPercent": 30},
                   {"kind": "low_pass", "enabled": true, "cutoffHertz": 2400}]
    }]);
    value["tracks"][0]["inserts"] = json!([
        {"kind": "high_pass", "enabled": true, "cutoffHertz": 85},
        {"kind": "de_esser", "enabled": true, "frequencyHertz": 6500,
         "thresholdCentibels": -2400, "reductionCentibels": 600}
    ]);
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
    let mut invalid_de_esser = value.clone();
    invalid_de_esser["tracks"][0]["inserts"][1]["reductionCentibels"] = json!(1801);
    let mut invalid_low_pass = value.clone();
    invalid_low_pass["buses"][0]["inserts"][2]["cutoffHertz"] = json!(24000);
    let mut invalid_delay = value;
    invalid_delay["buses"][0]["inserts"][1]["feedbackPercent"] = json!(91);
    for invalid in [
        duplicate,
        twice,
        missing,
        invalid_insert,
        invalid_de_esser,
        invalid_low_pass,
        invalid_delay,
    ] {
        assert_eq!(
            parse(invalid).validate(),
            Err(SoundAssemblyError::InvalidMixer)
        );
    }
}

#[test]
fn dynamics_round_trip_and_retain_a_deleted_key_identity() {
    let mut value = serde_json::to_value(document()).unwrap();
    let key_track = value["tracks"][1]["id"].clone();
    value["tracks"][0]["inserts"] = json!([
        {"kind": "dynamic_eq", "enabled": true, "frequencyHertz": 3000, "qHundredths": 150,
         "thresholdCentibels": -2600, "rangeCentibels": -450, "attackMillis": 18, "releaseMillis": 160}
    ]);
    value["buses"] = json!([{
        "id": Uuid::now_v7(), "name": "Music",
        "inserts": [{"kind": "sidechain_compressor", "enabled": true, "keyTrackId": key_track,
            "thresholdCentibels": -3000, "ratioTenths": 30, "attackMillis": 25,
            "holdMillis": 140, "releaseMillis": 320, "reductionCentibels": 600}]
    }]);
    let parse = |value: Value| serde_json::from_value::<SoundAssembly>(value).unwrap();
    let mix = parse(value.clone());
    mix.validate().unwrap();
    assert_eq!(parse(serde_json::to_value(&mix).unwrap()), mix);
    let mut missing = value.clone();
    missing["tracks"].as_array_mut().unwrap().remove(1);
    let missing = parse(missing);
    missing.validate().unwrap();
    assert_eq!(
        serde_json::to_value(&missing).unwrap()["buses"][0]["inserts"][0]["keyTrackId"],
        key_track
    );

    let mut unset = value.clone();
    unset["buses"][0]["inserts"][0]["keyTrackId"] = Value::Null;
    let unset = parse(unset);
    unset.validate().unwrap();
    assert!(
        serde_json::to_value(unset).unwrap()["buses"][0]["inserts"][0]
            .get("keyTrackId")
            .is_none()
    );
    for (strip, key, bad) in [
        ("tracks", "qHundredths", json!(39)),
        ("tracks", "rangeCentibels", json!(-1201)),
        ("buses", "holdMillis", json!(501)),
        ("buses", "keyTrackId", json!(Uuid::nil())),
    ] {
        let mut invalid = value.clone();
        invalid[strip][0]["inserts"][0][key] = bad;
        assert_eq!(
            parse(invalid).validate(),
            Err(SoundAssemblyError::InvalidMixer)
        );
    }
}
