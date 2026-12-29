use super::*;

fn rough_cut_context() -> Context {
    serde_json::from_value(json!({
        "mode":"multitrack", "scope":"project", "base":"rough-cut", "durationMs":10000,
        "transcript":[
            {"id":"speech-1","startMs":1200,"endMs":2400,"speaker":"Host","text":"We should keep the study rooms."},
            {"id":"speech-2","startMs":2400,"endMs":2700,"speaker":"Guest","text":"Evening access matters."},
            {"id":"speech-3","startMs":2600,"endMs":2900,"speaker":"Host","text":"Keep the existing hours as well."}
        ],
        "state":{"roughCutSections":[{"id":"section-1","startMs":4500,"endMs":6900,"label":"Second verse"}]}
    })).unwrap()
}

#[test]
fn rough_cut_anchors_to_speech_and_keeps_adjacent_words() {
    let mut draft = Draft::new(rough_cut_context()).unwrap();
    let args = json!({"first_id":"speech-1","last_id":"speech-1","reason":"Repeated line"});
    let staged = draft.execute(ROUGH_CUT_TOOL, args.clone()).unwrap();
    assert_eq!(staged["start_ms"], 1080);
    assert_eq!(staged["end_ms"], 2400);
    assert!(draft.execute(ROUGH_CUT_TOOL, args).is_err());
    assert_eq!(
        draft
            .execute(
                ROUGH_CUT_TOOL,
                json!({"first_id":"speech-2","last_id":"speech-2","reason":"Shorten"})
            )
            .unwrap_err(),
        "rough_cut_splits_a_spoken_passage"
    );
    let proposal = draft.proposal().unwrap();
    let saved = serde_json::to_value(&proposal.edits[0]).unwrap();
    let mut replay = Draft::new(rough_cut_context()).unwrap();
    replay.execute("wave_stage_edit", saved.clone()).unwrap();
    assert_eq!(replay.proposal(), Some(proposal));
    let mut stale = saved;
    stale["end_ms"] = json!(2700);
    assert_eq!(
        Draft::new(rough_cut_context())
            .unwrap()
            .execute("wave_stage_edit", stale)
            .unwrap_err(),
        "rough_cut_evidence_changed"
    );
}

#[test]
fn music_rough_cut_uses_section_boundaries_without_transcript() {
    let mut context = rough_cut_context();
    context.transcript.clear();
    let args = json!({"first_id":"section-1","last_id":"section-1","reason":"Remove the repeated section"});
    let mut draft = Draft::new(context.clone()).unwrap();
    let staged = draft.execute(ROUGH_CUT_TOOL, args.clone()).unwrap();
    assert_eq!(staged["start_ms"], 4500);
    assert_eq!(staged["end_ms"], 6900);
    context.scope = "selection".into();
    assert!(
        Draft::new(context)
            .unwrap()
            .execute(ROUGH_CUT_TOOL, args)
            .is_err()
    );
}

#[test]
fn rhythm_music_cut_resolves_bars_and_requires_the_exact_duration_and_anchors() {
    let context: Context = serde_json::from_value(json!({
        "mode":"multitrack", "scope":"music", "base":"rhythm-score", "durationMs":50000,
        "state":{"musicCutGrid":{"first_bar":1,"bar_count":20,"tempo_bpm":96,
            "meter_numerator":4,"meter_denominator":4}}
    }))
    .unwrap();
    let mut draft = Draft::new(context.clone()).unwrap();
    assert!(
        draft
            .execute("wave_prepare_action", json!({"action":"export"}))
            .is_err()
    );
    let mut input = json!({
        "target_ms":15000,
        "cuts":[{"first_bar":9,"last_bar":18},{"first_bar":1,"last_bar":4}],
        "keep_bars":[20,5,19],
        "reason":"Keep the opening theme statement and closing cadence."
    });
    let mut wrong = input.clone();
    wrong["target_ms"] = json!(14000);
    let refused = draft.execute(MUSIC_CUT_TOOL, wrong).unwrap();
    assert_eq!(refused["staged"], false);
    assert_eq!(refused["result_ms"], 15000);
    assert!(draft.proposal().is_none());
    input["cuts"][1]["last_bar"] = json!(5);
    assert_eq!(
        draft.execute(MUSIC_CUT_TOOL, input.clone()).unwrap_err(),
        "music_cut_removes_a_protected_bar"
    );
    input["cuts"][1]["last_bar"] = json!(4);
    let staged = draft.execute(MUSIC_CUT_TOOL, input.clone()).unwrap();
    assert_eq!(staged["edit"]["cuts"][0]["start_ms"], 0);
    assert_eq!(staged["edit"]["cuts"][0]["end_ms"], 10000);
    assert_eq!(staged["edit"]["cuts"][1]["start_ms"], 20000);
    assert_eq!(staged["edit"]["cuts"][1]["end_ms"], 45000);
    let proposal = draft.proposal().unwrap();
    assert!(proposal.is_music_cut());
    assert_eq!(proposal.reviewed_rough_cut_targets().unwrap().len(), 2);
    let mut replay = Draft::new(context.clone()).unwrap();
    replay
        .execute("wave_stage_edit", staged["edit"].clone())
        .unwrap();
    assert_eq!(replay.proposal(), Some(proposal));
    let mut stale = context;
    stale.state["musicCutGrid"] = Value::Null;
    assert_eq!(
        Draft::new(stale)
            .unwrap()
            .execute(MUSIC_CUT_TOOL, input)
            .unwrap_err(),
        "music_cut_needs_aligned_rhythm_stems"
    );
}

#[test]
fn dialogue_batch_only_stages_pinned_ranges_on_selected_clips() {
    let context: Context = serde_json::from_value(json!({
        "mode": "multitrack", "base": "dialogue", "scope": "selection", "durationMs": 80000,
        "selectedClips": ["near", "far"], "state": {"tracks": [{"id": "dialogue", "clips": [
            {"id":"near","timelineStartMillis":10000,"sourceStartMillis":0,"sourceEndMillis":20000},
            {"id":"far","timelineStartMillis":40000,"sourceStartMillis":0,"sourceEndMillis":20000},
            {"id":"clean","timelineStartMillis":70000,"sourceStartMillis":0,"sourceEndMillis":10000}
        ]}]}
    }))
    .unwrap();
    let mut draft = Draft::new(context).unwrap();
    let repair = |clip, start, end, operations| {
        json!({
            "clip_id": clip, "start_ms": start, "end_ms": end, "operations": operations
        })
    };
    let denoise = json!([{"operation":"denoise"}]);
    assert!(
        draft
            .execute(
                DIALOGUE_TOOL,
                repair("clean", 70000, 75000, denoise.clone())
            )
            .is_err()
    );
    assert!(
        draft
            .execute(DIALOGUE_TOOL, repair("near", 9000, 12000, denoise.clone()))
            .is_err()
    );
    draft
        .execute(DIALOGUE_TOOL, repair("near", 12000, 16000, denoise.clone()))
        .unwrap();
    assert!(
        draft
            .execute(DIALOGUE_TOOL, repair("near", 12000, 16000, denoise.clone()))
            .is_err()
    );
    assert!(
        draft
            .execute(DIALOGUE_TOOL, repair("near", 15000, 20000, denoise.clone()))
            .is_err()
    );
    draft
        .execute(DIALOGUE_TOOL, repair("near", 16000, 20000, denoise))
        .unwrap();
    assert!(
        draft
            .execute(
                "wave_stage_edit",
                json!({"operation":"clip_gain","clip_id":"near","value":10})
            )
            .is_err()
    );
    draft
        .execute(
            DIALOGUE_TOOL,
            repair(
                "far",
                44000,
                48000,
                json!([{"operation":"gain","delta_centibels":-400}]),
            ),
        )
        .unwrap();
    let proposal = draft.proposal().unwrap();
    let ranges = proposal.reviewed_dialogue_targets().unwrap();
    assert_eq!(ranges.len(), 3);
    assert_eq!(
        ranges
            .iter()
            .filter(|range| range.clip_id == "near")
            .count(),
        2
    );
    assert_eq!(
        proposal.reviewed_clip_targets().unwrap(),
        ["far", "near"].into_iter().collect()
    );
}

#[test]
fn volume_points_are_project_scoped_and_reviewed_as_a_single_kind_of_edit() {
    let context: Context = serde_json::from_value(json!({
        "mode": "multitrack", "base": "current", "scope": "project", "durationMs": 9000,
        "selection": null, "state": {"tracks": [{"id": "room"}]}
    }))
    .unwrap();
    let mut draft = Draft::new(context.clone()).unwrap();
    let point = |track: &str, time, value| {
        json!({
            "operation": "track_volume_point", "track_id": track, "start_ms": time, "value": value
        })
    };
    assert!(
        draft
            .execute("wave_stage_edit", point("missing", 5000, 0))
            .is_err()
    );
    assert!(
        draft
            .execute("wave_stage_edit", point("room", 9001, 0))
            .is_err()
    );
    assert!(
        draft
            .execute("wave_stage_edit", point("room", 5000, -9601))
            .is_err()
    );
    draft
        .execute("wave_stage_edit", point("room", 5000, -600))
        .unwrap();
    assert!(
        draft
            .execute("wave_stage_edit", point("room", 5000, -300))
            .is_err()
    );
    assert!(
        draft
            .execute(
                "wave_stage_edit",
                json!({"operation":"track_gain", "track_id":"room", "value":0})
            )
            .is_err()
    );
    draft
        .execute("wave_stage_edit", point("room", 8500, 0))
        .unwrap();
    assert_eq!(draft.proposal().unwrap().edits.len(), 2);

    let mut selection = Context {
        scope: "selection".into(),
        ..context
    };
    selection.selected_tracks.push("room".into());
    let mut selection = Draft::new(selection).unwrap();
    assert!(
        selection
            .execute("wave_stage_edit", point("room", 5000, 0))
            .is_err()
    );
}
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
        "selectedClips":["clip","adjacent"],"selection":{"startMs":1000,"endMs":4000},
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

#[test]
fn explicit_time_selection_cannot_become_a_whole_clip_edit() {
    let context = serde_json::from_value(json!({
        "mode":"multitrack","scope":"selection","base":"pinned","durationMs":5000,
        "selectedClips":["clip"],"selection":{"startMs":1500,"endMs":2500},
        "state":{
            "timeSelection":{"start":1500,"end":2500},
            "timelineSelection":{"clip_id":"clip","start_ms":1500,"end_ms":2500},
            "tracks":[{"id":"track","clips":[{"id":"clip","sourceStartMillis":0,"sourceEndMillis":5000}]}]
        }
    })).unwrap();
    let mut draft = Draft::new(context).unwrap();
    assert!(
        draft
            .execute(
                "wave_stage_edit",
                json!({"operation":"clip_gain","clip_id":"clip","value":300})
            )
            .is_err()
    );
    draft.execute(
        timeline_plan::TOOL,
        json!({"start_ms":1500,"end_ms":2500,"operations":[{"operation":"gain","delta_centibels":300}]}),
    ).unwrap();
}

#[test]
fn local_repair_requires_one_bounded_clip_range() {
    let context = json!({
        "mode":"multitrack","scope":"selection","base":"pinned","durationMs":70000,
        "selectedClips":["clip","adjacent"],"selection":{"startMs":1000,"endMs":61000},
        "state":{"timelineSelection":{"clip_id":"clip","start_ms":1000,"end_ms":61000}}
    });
    let action = json!({"action":"speech_restore"});
    let try_stage = |value| {
        let context = serde_json::from_value(value).unwrap();
        Draft::new(context)
            .unwrap()
            .execute("wave_prepare_action", action.clone())
    };
    assert!(try_stage(context.clone()).is_ok());
    let mut too_long = context.clone();
    too_long["state"]["timelineSelection"]["end_ms"] = json!(61001);
    assert!(try_stage(too_long).is_err());
    let mut unselected_clip = context.clone();
    unselected_clip["state"]["timelineSelection"]["clip_id"] = json!("unselected");
    assert!(try_stage(unselected_clip).is_err());
    let mut outside_clip = context;
    outside_clip["state"]["timelineSelection"] = Value::Null;
    assert!(try_stage(outside_clip).is_err());
}
