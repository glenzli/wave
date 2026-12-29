use super::*;
use crate::assistant::draft::{Draft, Edit};

fn context() -> Context {
    let tracks = ["voice", "room", "hall"].map(|name| {
        json!({
            "id":name,
            "outputBusId":null,
            "clips":[{
                "id": format!("{name}-clip"),
                "timelineStartMillis":0,
                "sourceStartMillis":250,
                "sourceEndMillis":16250,
                "fadeInMillis":25,
                "fadeOutMillis":25,
                "sceneEnvelopeAvailable":true
            }]
        })
    });
    serde_json::from_value(json!({
        "mode":"multitrack",
        "scope":"selection",
        "base":"scene-fixture",
        "durationMs":16000,
        "selection":{"startMs":900,"endMs":12400},
        "selectedClips":["voice-clip"],
        "selectedTracks":["voice"],
        "state":{"tracks":tracks}
    }))
    .unwrap()
}

fn plan() -> SceneTransition {
    serde_json::from_value(json!({
        "dialogue_clip_id":"voice-clip",
        "room_tone_clip_id":"room-clip",
        "hall_tone":{"clip_id":"hall-clip","gain_centibels":-1400},
        "start_ms":1100,"opening_ms":5100,"arrival_ms":7100,"end_ms":12100,
        "far_gain_centibels":-1100,"wall_percent":88,
        "room_tone_gain_centibels":800,"room_return_centibels":-1550,
        "room_decay_ms":1200,"reason":"Match the door cue and carry the room into the close line."
    }))
    .unwrap()
}

#[test]
fn scene_is_reviewed_as_one_edit_and_revalidated_from_history() {
    let mut draft = Draft::new(context()).unwrap();
    draft.execute(TOOL, json!(plan())).unwrap();
    let proposal = draft.proposal().unwrap();
    assert!(matches!(
        &proposal.edits[..],
        [Edit::SceneTransition { .. }]
    ));
    assert!(draft.execute(TOOL, json!(plan())).is_err());
    assert!(
        draft
            .execute(
                "wave_stage_edit",
                json!({"operation":"track_gain","track_id":"voice","value":0})
            )
            .is_err()
    );
    let mut reopened = Draft::new(context()).unwrap();
    reopened
        .execute("wave_stage_edit", json!(proposal.edits[0]))
        .unwrap();
    assert_eq!(Some(proposal), reopened.proposal());
}

#[test]
fn scene_cannot_touch_clip_edges_existing_envelopes_or_other_routing() {
    let mut outside = plan();
    outside.end_ms = 13000;
    assert!(outside.validate(&context()).is_err());
    let mut current = context();
    current.state["tracks"][0]["clips"][0]["sceneEnvelopeAvailable"] = json!(false);
    assert!(plan().validate(&current).is_err());
    current = context();
    current.state["tracks"][0]["sends"] = json!([{"busId":"room-return","gainCentibels":-800}]);
    assert!(plan().validate(&current).is_err());
    current = context();
    current.state["tracks"][0]["clips"][0]["fadeInMillis"] = json!(1800);
    assert!(plan().validate(&current).is_err());
    let mut repeated = plan();
    repeated.hall_tone.as_mut().unwrap().clip_id = "room-clip".to_owned();
    assert!(repeated.validate(&context()).is_err());
}
