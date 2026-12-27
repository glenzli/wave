use super::*;
use crate::{AssemblyBus, AssemblyTrack};
use serde_json::json;
use uuid::Uuid;

#[test]
fn an_old_strip_omits_the_default_lane_on_round_trip() {
    let id = Uuid::new_v4();
    let mut track = json!({
        "id": id, "name": "Dialogue", "gainCentibels": -150, "panPercent": 0,
        "muted": false, "solo": false, "clips": []
    });
    let bus = json!({"id": id, "name": "Voices"});
    let previous_track: AssemblyTrack = serde_json::from_value(track.clone()).unwrap();
    let previous_bus: AssemblyBus = serde_json::from_value(bus).unwrap();
    assert_eq!(serde_json::to_value(previous_track).unwrap(), track);
    assert!(
        serde_json::to_value(previous_bus)
            .unwrap()
            .get("volumeAutomation")
            .is_none()
    );

    let bypassed = json!({
        "enabled": false,
        "points": [{"timelineMillis": 2000, "gainCentibels": -600}]
    });
    track["volumeAutomation"] = bypassed.clone();
    let reopened: AssemblyTrack = serde_json::from_value(track).unwrap();
    reopened.validate().unwrap();
    assert_eq!(
        serde_json::to_value(reopened).unwrap()["volumeAutomation"],
        bypassed
    );
}

#[test]
fn automation_times_are_unique_and_valid_even_when_bypassed() {
    let point = VolumeAutomationPoint {
        timeline_millis: 2500,
        gain_centibels: -900,
    };
    let mut lane = VolumeAutomation {
        enabled: false,
        points: vec![point],
    };
    lane.validate().unwrap();
    lane.points.push(point);
    assert_eq!(
        lane.validate(),
        Err(SoundAssemblyError::InvalidVolumeAutomation)
    );
    lane.points[1].timeline_millis = MAX_ASSEMBLY_DURATION_MILLIS;
    lane.validate().unwrap();
    lane.points[1].timeline_millis += 1;
    assert!(lane.validate().is_err());
    lane.points[1].timeline_millis = 3000;
    lane.points[1].gain_centibels = MIN_VOLUME_AUTOMATION_CENTIBELS - 1;
    assert!(lane.validate().is_err());
}
