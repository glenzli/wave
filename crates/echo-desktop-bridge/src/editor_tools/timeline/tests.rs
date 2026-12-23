use super::*;

fn segment() -> SourceSegment {
    SourceSegment {
        source_start_millis: 0,
        source_end_millis: 100,
        state: SegmentState::Audible,
        gain_centibels: -100,
        fade_in_millis: 5,
        fade_out_millis: 10,
        fade_in_curve: FadeCurve::Smooth,
        fade_out_curve: FadeCurve::EqualPower,
        gap_after_millis: 20,
    }
}

#[test]
fn complete_named_snapshot_rejects_missing_unknown_duplicate_and_wrong_types() {
    let full = serde_json::to_value(segment()).unwrap();
    assert_eq!(
        serde_json::from_value::<SourceSegment>(full.clone()).unwrap(),
        segment()
    );
    for field in full.as_object().unwrap().keys() {
        let mut incomplete = full.clone();
        incomplete.as_object_mut().unwrap().remove(field);
        assert!(
            serde_json::from_value::<SourceSegment>(incomplete).is_err(),
            "accepted missing {field}"
        );
    }
    for (field, value) in [
        ("unexpected", json!(0)),
        ("state", json!(0)),
        ("state", json!("deleted")),
        ("fade_in_curve", json!("unknown")),
        ("source_start_millis", json!(-1)),
        ("source_end_millis", json!(100.5)),
        ("gain_centibels", json!(0.5)),
        ("gap_after_millis", Value::Null),
    ] {
        let mut invalid = full.clone();
        invalid[field] = value;
        assert!(
            serde_json::from_value::<SourceSegment>(invalid).is_err(),
            "accepted {field}"
        );
    }
    let duplicate =
        serde_json::to_string(&full)
            .unwrap()
            .replacen("{", "{\"state\":\"hidden\",", 1);
    assert!(serde_json::from_str::<SourceSegment>(&duplicate).is_err());
}

#[test]
fn domain_and_native_projection_preserve_all_source_fields_and_output_semantics() {
    let mut audible = segment();
    audible.source_end_millis = 40;
    let mut hidden = segment();
    hidden.source_start_millis = 40;
    hidden.source_end_millis = 60;
    hidden.state = SegmentState::Hidden;
    let mut muted = segment();
    muted.source_start_millis = 60;
    muted.state = SegmentState::Muted;
    muted.fade_in_curve = FadeCurve::EqualPower;
    muted.fade_out_curve = FadeCurve::Linear;
    let values = [audible, hidden, muted];
    let timeline = domain(0, 100, &values).unwrap();
    assert_eq!(timeline.output_duration_millis(), 140);
    assert_eq!(from_domain(&timeline), values);
    for (value, state, curves) in [
        (audible, 0, (1, 2)),
        (hidden, 2, (1, 2)),
        (muted, 1, (2, 0)),
    ] {
        let wire = value.native();
        assert_eq!(
            (wire.state, wire.fade_in_curve, wire.fade_out_curve),
            (state, curves.0, curves.1)
        );
        assert_eq!(wire.source_start_millis, value.source_start_millis);
        assert_eq!(wire.source_end_millis, value.source_end_millis);
        assert_eq!(wire.gain_centibels, -100);
        assert_eq!(
            (
                wire.fade_in_millis,
                wire.fade_out_millis,
                wire.gap_after_millis
            ),
            (5, 10, 20)
        );
    }
}

#[test]
fn domain_rejects_invalid_coverage_and_validates_inaudible_parameters() {
    assert!(domain(0, 100, &[]).is_err());
    assert!(domain(0, 100, &[segment(); 129]).is_err());
    let mut hidden = segment();
    hidden.state = SegmentState::Hidden;
    hidden.gap_after_millis = 0;
    assert!(domain(0, 100, &[hidden]).is_err());
    hidden.gap_after_millis = 1;
    assert_eq!(
        domain(0, 100, &[hidden]).unwrap().output_duration_millis(),
        1
    );
    for invalid in [
        SourceSegment {
            source_start_millis: 1,
            ..hidden
        },
        SourceSegment {
            source_end_millis: 99,
            ..hidden
        },
        SourceSegment {
            gain_centibels: 1201,
            ..hidden
        },
        SourceSegment {
            fade_in_millis: u64::MAX,
            ..hidden
        },
        SourceSegment {
            gap_after_millis: echo_domain::MAX_EDIT_GAP_MILLIS + 1,
            ..hidden
        },
    ] {
        assert!(domain(0, 100, &[invalid]).is_err());
    }
}

#[test]
fn full_128_region_snapshot_fits_the_advertised_bounded_transport() {
    let values: Vec<_> = (0..128_u64)
        .map(|index| SourceSegment {
            source_start_millis: index * 100,
            source_end_millis: (index + 1) * 100,
            ..segment()
        })
        .collect();
    assert!(domain(0, 12_800, &values).is_ok());
    let request = json!({"command":"apply","request_key":"full-snapshot","base":{
        "session_id":"s".repeat(36),"asset_id":"a".repeat(36),"content_hash_blake3":"b".repeat(64),
        "adjustment_revision":i64::MAX,"graph_hash_blake3":"c".repeat(64)},
        "gain_centibels":0,"segments":values});
    let bytes = serde_json::to_vec(&request).unwrap();
    assert!(bytes.len() > 16_384);
    assert!(bytes.len() < 65_536);
    let parsed: crate::editor_tools::protocol::Request = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(serde_json::to_value(parsed).unwrap(), request);
}
