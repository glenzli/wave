use super::*;

fn selected_project() -> (Session, Proposal) {
    let mut session = Session::new();
    let project_id = Uuid::new_v4();
    let clip_id = Uuid::new_v4();
    session.context = Some(Context {
        project_id,
        revision_id: 14,
        title: "Test project".into(),
        selection: Some(Selection {
            clip_id,
            track_id: Uuid::new_v4(),
            asset_id: Uuid::new_v4(),
            start_ms: 1000,
            end_ms: 8000,
        }),
        available: true,
        duration_ms: 8000,
        tracks: Vec::new(),
    });
    let proposal = Proposal {
        request_id: "test-transition".into(),
        workspace_id: session.workspace_id,
        project_id,
        revision_id: 14,
        clip_id,
        plan: Plan {
            start_ms: 1200,
            end_ms: 4200,
            operations: vec![
                Operation::Denoise,
                Operation::GenerateSound {
                    prompt: "A brief sweep of air".into(),
                    duration_seconds: 3,
                    ambience: false,
                },
                Operation::PlaceSound {
                    start_ms: 4200,
                    track_id: None,
                },
            ],
        },
    };
    (session, proposal)
}

#[test]
fn proposal_is_bound_to_revision_and_selection_and_replays_once() {
    let (mut session, proposal) = selected_project();
    let mut invalid = proposal.clone();
    invalid.revision_id -= 1;
    assert_eq!(session.stage(invalid), Err("selection_changed"));
    let mut outside = proposal.clone();
    outside.plan.end_ms = 8001;
    assert_eq!(session.stage(outside), Err("selection_changed"));
    let queued = session.stage(proposal.clone()).unwrap();
    assert_eq!(queued["status"], "queued");
    assert_eq!(queued["transition_start_ms"], 4200);
    assert_eq!(queued["transition_duration_ms"], 3000);
    assert_eq!(session.stage(proposal.clone()).unwrap(), queued);
    assert_eq!(session.jobs.len(), 1);
    let mut conflict = proposal.clone();
    conflict.plan.operations.push(Operation::Gain {
        delta_centibels: 100,
    });
    assert_eq!(session.stage(conflict), Err("request_id_conflict"));
    let mut parallel = proposal;
    parallel.request_id = "another-request".into();
    assert_eq!(session.stage(parallel), Err("editor_busy"));
}

#[test]
fn codex_registration_preserves_other_connections_and_reuses_authorization() {
    let endpoint = "http://127.0.0.1:14321/mcp";
    let before = "[mcp_servers.storybook]\nurl = 'http://127.0.0.1:14320/mcp'\n";
    let (after, authorization) = codex_config(before, endpoint).unwrap();
    assert_eq!(
        codex_config(&after, endpoint).unwrap(),
        (after.clone(), authorization)
    );
    let parsed = after.parse::<DocumentMut>().unwrap();
    assert_eq!(
        parsed["mcp_servers"]["storybook"]["url"].as_str(),
        Some("http://127.0.0.1:14320/mcp")
    );
    assert_eq!(
        parsed["mcp_servers"]["wave"]["url"].as_str(),
        Some(endpoint)
    );
    assert_eq!(
        codex_config(
            "[mcp_servers.wave]\nurl = 'http://elsewhere.test/mcp'",
            endpoint
        ),
        Err("wave_registration_conflict")
    );
}
