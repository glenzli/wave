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
                ambience: false,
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

#[test]
fn generated_replacement_requires_a_candidate_that_covers_only_the_pinned_range() {
    let plan: Plan = serde_json::from_value(json!({
        "start_ms": 1300, "end_ms": 3700,
        "operations": [
            {"operation": "generate_sound", "prompt": "A quiet room air bed", "duration_seconds": 3, "ambience": true},
            {"operation": "replace_sound"}
        ]
    }))
    .unwrap();
    let compiled = plan.compile().unwrap();
    assert_eq!(compiled.replacement, Some(Replacement::Generated));
    assert!(compiled.sound.unwrap().ambience);
    assert_eq!((compiled.start_ms, compiled.end_ms), (1300, 3700));

    let without_sound = Plan {
        operations: vec![Operation::ReplaceSound { material_id: None }],
        ..plan.clone()
    };
    assert_eq!(
        without_sound.compile().unwrap_err(),
        "replace_sound_requires_generation"
    );
    let too_short = Plan {
        end_ms: 4600,
        ..plan.clone()
    };
    assert_eq!(
        too_short.compile().unwrap_err(),
        "generated_sound_does_not_cover_replacement_range"
    );
    let mut conflict = plan.clone();
    conflict.operations.push(Operation::Denoise);
    assert_eq!(
        conflict.compile().unwrap_err(),
        "replace_sound_requires_its_own_range"
    );

    let id = AssetId::new();
    let existing = Plan {
        operations: vec![Operation::ReplaceSound {
            material_id: Some(id),
        }],
        ..plan.clone()
    };
    let compiled = existing.compile().unwrap();
    assert_eq!(compiled.replacement, Some(Replacement::Material(id)));
    assert!(compiled.sound.is_none());
    let mut ambiguous = existing;
    ambiguous.operations.push(plan.operations[0].clone());
    assert_eq!(
        ambiguous.compile().unwrap_err(),
        "choose_one_replacement_sound"
    );
}
