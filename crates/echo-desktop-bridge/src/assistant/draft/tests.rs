use super::*;
#[test]
fn scoped_proposals_only_admit_selected_ranges_and_preserve_base() {
    let context:Context=serde_json::from_value(json!({"mode":"waveform","base":"frozen","scope":"selection","durationMs":4000,"selection":{"startMs":1000,"endMs":2000},"state":{"trimStartMillis":0,"trimEndMillis":4000}})).unwrap();
    let mut draft = Draft::new(context).unwrap();
    assert!(
        draft
            .execute(
                "wave_stage_edit",
                json!({"operation":"hide","start_ms":500,"end_ms":2000})
            )
            .is_err()
    );
    assert!(
        draft
            .execute("wave_stage_edit", json!({"operation":"gain","value":300}))
            .is_err()
    );
    draft
        .execute(
            "wave_stage_edit",
            json!({"operation":"hide","start_ms":1250,"end_ms":1900}),
        )
        .unwrap();
    assert_eq!(draft.proposal().unwrap().base, "frozen");
    assert_eq!(draft.proposal().unwrap().edits.len(), 1);
    assert!(draft.execute("unrelated_tool", json!({})).is_err());
}
#[test]
fn track_scope_and_duration_budgets_are_enforced() {
    let context:Context=serde_json::from_value(json!({"mode":"multitrack","base":"x","scope":"selection","durationMs":1000,"selection":null,"selectedTracks":["track1"],"selectedClips":["one"],"state":{"tracks":[{"id":"track1","clips":[{"id":"one","sourceStartMillis":0,"sourceEndMillis":1000}]}]}})).unwrap();
    let mut draft = Draft::new(context).unwrap();
    assert!(
        draft
            .execute(
                "wave_stage_edit",
                json!({"operation":"track_gain","track_id":"other","value":1})
            )
            .is_err()
    );
    assert!(
        draft
            .execute(
                "wave_stage_edit",
                json!({"operation":"clip_fades","clip_id":"one","fade_in_ms":600,"fade_out_ms":600})
            )
            .is_err()
    );
    draft
        .execute(
            "wave_stage_edit",
            json!({"operation":"track_gain","track_id":"track1","value":-300}),
        )
        .unwrap();
    assert!(
        draft
            .execute("wave_prepare_action", json!({"action":"vox_dubbing"}))
            .is_err()
    );
    let context = draft.context.clone();
    let mut action = Draft::new(context).unwrap();
    action
        .execute("wave_prepare_action", json!({"action":"vox_dubbing"}))
        .unwrap();
    assert!(
        action
            .execute(
                "wave_stage_edit",
                json!({"operation":"track_gain","track_id":"track1","value":50})
            )
            .is_err()
    );
}

#[test]
fn the_native_chat_stages_the_same_composable_operations_as_mcp() {
    let draft_context = serde_json::from_value(json!({
        "mode":"multitrack","scope":"selection","base":"pinned","durationMs":5000,
        "selectedClips":["clip"],"selection":{"startMs":1000,"endMs":4000},
        "state":{"timelineSelection":{"clip_id":"clip","start_ms":1250,"end_ms":3500},"tracks":[]}
    }))
    .unwrap();
    let mut draft = Draft::new(draft_context).unwrap();
    let plan = json!({"start_ms":1250,"end_ms":3500,"operations":[{"operation":"gain","delta_centibels":200},{"operation":"denoise"}]});
    let mut outside = plan.clone();
    outside["start_ms"] = json!(1000);
    assert!(draft.execute(timeline_plan::TOOL, outside).is_err());
    draft.execute(timeline_plan::TOOL, plan.clone()).unwrap();
    let proposal = draft.proposal().unwrap();
    assert_eq!(proposal.base, "pinned");
    assert_eq!(serde_json::to_value(proposal.timeline_plan).unwrap(), plan);
    assert!(
        draft
            .execute("wave_prepare_action", json!({"action":"export"}))
            .is_err()
    );
}
