use super::*;

#[test]
fn operation_lists_have_one_retained_range_and_a_valid_generated_destination() {
    let plan = Plan {
        start_ms: 1000,
        end_ms: 70000,
        operations: vec![
            Operation::Gain {
                delta_centibels: -325,
            },
            Operation::Denoise,
            Operation::Trim {
                start_ms: 2000,
                end_ms: 5000,
            },
            Operation::GenerateSound {
                prompt: "Air sweep".into(),
                duration_seconds: 2,
            },
            Operation::PlaceSound {
                start_ms: 5500,
                track_id: None,
            },
        ],
    };
    let result = plan.compile().unwrap();
    assert_eq!(
        (result.start_ms, result.end_ms, result.gain),
        (2000, 5000, Some(-325))
    );
    assert_eq!(result.placement.unwrap().start_ms, 5500);
    assert!(result.trim && result.denoise);
    let duplicate = Plan {
        operations: vec![Operation::Denoise, Operation::Denoise],
        ..plan.clone()
    };
    assert!(duplicate.compile().is_err());
    let placement_only = Plan {
        operations: vec![Operation::PlaceSound {
            start_ms: 5500,
            track_id: None,
        }],
        ..plan.clone()
    };
    assert_eq!(
        placement_only.compile().unwrap_err(),
        "place_sound_requires_generation"
    );
    let gain_only = Plan {
        operations: vec![Operation::Gain {
            delta_centibels: -100,
        }],
        ..plan
    };
    assert!(gain_only.compile().is_ok());
}
