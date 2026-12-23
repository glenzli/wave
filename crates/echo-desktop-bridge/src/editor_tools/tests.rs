use super::*;
use std::fs;
struct Fixture {
    directory: PathBuf,
    root: PathBuf,
    session: Box<LibrarySession>,
}
impl Fixture {
    fn new() -> Self {
        let directory = std::env::temp_dir().join(format!("echo-tools-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&directory).unwrap();
        // The stdio host canonicalizes its home before opening a session.
        let directory = directory.canonicalize().unwrap();
        let input = directory.join("original.wav");
        fs::write(&input, wav(16, 1)).unwrap();
        let root = directory.join("session");
        crate::editor_session::import(&root, &input).unwrap();
        let session = open(&root, &uuid::Uuid::new_v4().to_string()).unwrap();
        Self {
            directory,
            root,
            session,
        }
    }
    fn send(&self, value: Value) -> Value {
        serde_json::from_str(&request(&self.session, &value.to_string())).unwrap()
    }
    fn snapshot(&self) -> Value {
        self.send(json!({"command":"snapshot"}))
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.directory);
    }
}
fn wav(bits: u16, channels: u16) -> Vec<u8> {
    let bytes = 4800 * u32::from(bits / 8) * u32::from(channels);
    let mut data = Vec::new();
    data.extend(b"RIFF");
    data.extend((36 + bytes).to_le_bytes());
    data.extend(b"WAVEfmt ");
    data.extend(16_u32.to_le_bytes());
    data.extend(1_u16.to_le_bytes());
    data.extend(channels.to_le_bytes());
    data.extend(48000_u32.to_le_bytes());
    data.extend((48000 * u32::from(channels) * u32::from(bits / 8)).to_le_bytes());
    data.extend((channels * (bits / 8)).to_le_bytes());
    data.extend(bits.to_le_bytes());
    data.extend(b"data");
    data.extend(bytes.to_le_bytes());
    data.resize(44 + bytes as usize, 0);
    data
}
#[test]
fn exact_base_apply_receipts_survive_restart_and_old_replay() {
    let f = Fixture::new();
    let first = f.snapshot();
    assert_eq!(first["ok"], true);
    let apply =
        json!({"command":"apply","request_key":"a","base":first["base"],"gain_centibels":-600});
    let receipt = f.send(apply.clone());
    assert_eq!(receipt["ok"], true, "{receipt}");
    let changed = f.send(
        json!({"command":"apply","request_key":"b","base":receipt["base"],"gain_centibels":-300}),
    );
    assert_eq!(changed["ok"], true);
    assert_eq!(f.send(apply.clone()), receipt);
    let reopened = open(&f.root, "").unwrap();
    assert_eq!(
        serde_json::from_str::<Value>(&request(&reopened, &apply.to_string())).unwrap(),
        receipt
    );
    assert_eq!(
        f.send(
            json!({"command":"apply","request_key":"a","base":first["base"],"gain_centibels":-601})
        )["error"]["code"],
        "request_key_conflict"
    );
    assert_eq!(
        f.send(
            json!({"command":"apply","request_key":"stale","base":first["base"],"gain_centibels":0})
        )["error"]["code"],
        "base_conflict"
    );
    assert_eq!(f.snapshot()["base"], changed["base"]);
}
#[test]
fn forged_base_unknown_fields_and_modified_media_fail_closed() {
    let f = Fixture::new();
    let snapshot = f.snapshot();
    let mut base = snapshot["base"].clone();
    base["graph_hash_blake3"] = json!("a".repeat(64));
    assert_eq!(
        f.send(json!({"command":"preview","base":base,"gain_centibels":0}))["error"]["code"],
        "base_conflict"
    );
    assert_eq!(
        f.send(json!({"command":"snapshot","extra":true}))["ok"],
        false
    );
    assert!(serde_json::from_str::<Request>(r#"{"command":"apply","request_key":"x","request_key":"y","base":{},"gain_centibels":0}"#).is_err());
    let path = verified_snapshot(&f.session).unwrap().path;
    let mut bytes = fs::read(&path).unwrap();
    bytes[50] = 1;
    fs::write(path, bytes).unwrap();
    assert_eq!(f.snapshot()["ok"], false);
    assert!(open(&f.root, "").is_err());
}
#[test]
fn apply_rolls_back_if_receipt_cannot_commit() {
    let f = Fixture::new();
    let before = f.snapshot();
    f.session.catalog().with_transaction(|tx| {
        tx.execute_batch("CREATE TRIGGER reject_receipt BEFORE INSERT ON catalog_meta WHEN NEW.key LIKE 'editor_tool_v1/request/%' BEGIN SELECT RAISE(ABORT,'injected receipt failure'); END;")?; Ok::<_,CatalogError>(())
    }).unwrap();
    let response=f.send(json!({"command":"apply","request_key":"rollback","base":before["base"],"gain_centibels":-600}));
    assert_eq!(response["ok"], false);
    assert_eq!(f.snapshot()["base"], before["base"]);
}
#[test]
fn published_but_unrecorded_file_recovers_with_identity_and_atomic_receipt() {
    for no_controls in [true, false] {
        let f = Fixture::new();
        let base = f.snapshot()["base"].clone();
        let destination = f.directory.join("output.wav");
        let export = json!({"command":"export","request_key":"export1","base":base,"destination":destination});
        let mut job = f.send(export.clone())["internal_render_job"].clone();
        // Both previously shipped pending shapes must recover: no controls at all,
        // and trim/fade controls without the later optional tone fields.
        if no_controls {
            job.as_object_mut().unwrap().remove("controls");
        } else {
            let controls = job["controls"].as_object_mut().unwrap();
            controls.remove("low_cut_hertz");
            controls.remove("equalizer");
            controls.remove("segments");
        }
        assert!(job.is_object());
        let candidate = f.directory.join(".echo-tool-fixture");
        let bytes = wav(24, 2);
        fs::write(&candidate, &bytes).unwrap();
        let evidence = json!({"sample_rate":48000,"channel_count":2,"bit_depth":24,"frame_count":4800,"size_bytes":bytes.len(),"integrated_lufs":-70.0,"true_peak_dbtp":-70.0,"source_disclosure_comment":job["source_disclosure_comment"]});
        f.session.catalog().with_transaction(|tx|{tx.execute_batch("CREATE TRIGGER reject_export BEFORE INSERT ON render_exports BEGIN SELECT RAISE(ABORT,'injected publication failure'); END;")?;Ok::<_,CatalogError>(())}).unwrap();
        let partial = publication::finish(
            &f.session,
            &job.to_string(),
            candidate.to_str().unwrap(),
            &evidence.to_string(),
            30000,
        )
        .unwrap();
        assert_eq!(partial["status"], "published_unrecorded", "{partial}");
        assert_eq!(fs::read(&destination).unwrap(), bytes);
        assert!(candidate.exists());
        assert_eq!(
            f.send(
                json!({"command":"apply","request_key":"blocked","base":base,"gain_centibels":-300})
            )["error"]["code"],
            "pending_export"
        );
        f.session
        .catalog()
        .with_transaction(|tx| {
            tx.execute_batch("DROP TRIGGER reject_export; CREATE TRIGGER reject_final_receipt BEFORE UPDATE ON catalog_meta WHEN NEW.key LIKE 'editor_tool_v1/request/%' BEGIN SELECT RAISE(ABORT,'injected final receipt failure'); END;")?;
            Ok::<_, CatalogError>(())
        })
        .unwrap();
        let failed_final = f.send(export.clone());
        assert_eq!(failed_final["status"], "published_unrecorded");
        assert!(candidate.exists());
        f.session
            .catalog()
            .with_transaction(|tx| {
                // Provenance was inserted before the final receipt UPDATE failed; the
                // shared transaction must roll it back and keep recovery authority.
                assert_eq!(
                    tx.query_row("SELECT count(*) FROM render_exports", [], |row| row
                        .get::<_, i64>(0))?,
                    0
                );
                assert_eq!(
                    echo_catalog::editor_tool_pending_export(tx)?.as_deref(),
                    Some("export1")
                );
                tx.execute_batch("DROP TRIGGER reject_final_receipt")?;
                Ok::<_, CatalogError>(())
            })
            .unwrap();
        let reopened = open(&f.root, "").unwrap();
        let recovered: Value =
            serde_json::from_str(&request(&reopened, &export.to_string())).unwrap();
        assert_eq!(recovered["ok"], true, "{recovered}");
        assert!(recovered["export_id"].as_i64().unwrap() > 0);
        assert!(!candidate.exists());
        assert_eq!(
            serde_json::from_str::<Value>(&request(&reopened, &export.to_string())).unwrap(),
            recovered
        );
    }
}
#[test]
fn same_bytes_without_candidate_inode_do_not_claim_a_foreign_file() {
    let f = Fixture::new();
    let destination = f.directory.join("foreign.wav");
    let export = json!({"command":"export","request_key":"race","base":f.snapshot()["base"],"destination":destination});
    let job = f.send(export.clone())["internal_render_job"].clone();
    let candidate = f.directory.join(".echo-tool-race");
    let bytes = wav(24, 2);
    fs::write(&candidate, &bytes).unwrap();
    fs::write(&destination, &bytes).unwrap();
    let evidence = json!({"sample_rate":48000,"channel_count":2,"bit_depth":24,"frame_count":4800,"size_bytes":bytes.len(),"integrated_lufs":-70.0,"true_peak_dbtp":-70.0,"source_disclosure_comment":job["source_disclosure_comment"]});
    let response = publication::finish(
        &f.session,
        &job.to_string(),
        candidate.to_str().unwrap(),
        &evidence.to_string(),
        30000,
    )
    .unwrap();
    assert_eq!(response["status"], "prepared_unresolved");
    assert_eq!(f.send(export.clone())["status"], "prepared_unresolved");
    assert_eq!(fs::read(&destination).unwrap(), bytes);
    fs::remove_file(&destination).unwrap();
    assert_eq!(f.send(export)["ok"], true);
}

#[test]
fn legacy_request_hash_bytes_are_stable_when_optional_controls_are_absent() {
    let base = r#"{"session_id":"session","asset_id":"asset","content_hash_blake3":"source","adjustment_revision":0,"graph_hash_blake3":"graph"}"#;
    for old in [
        format!(
            r#"{{"command":"apply","request_key":"first","base":{base},"gain_centibels":-600}}"#
        ),
        format!(
            r#"{{"command":"preview","base":{base},"gain_centibels":-600,"timeout_ms":30000}}"#
        ),
        format!(
            r#"{{"command":"export","request_key":"first","base":{base},"destination":"/tmp/export.wav","timeout_ms":30000}}"#
        ),
    ] {
        let parsed: Request = serde_json::from_str(&old).unwrap();
        assert_eq!(serde_json::to_string(&parsed).unwrap(), old);
        assert_eq!(
            digest(&parsed).unwrap(),
            blake3::hash(old.as_bytes()).to_hex().as_str()
        );
    }
}

#[test]
fn combined_controls_validate_atomically_and_omission_preserves_saved_values() {
    let f = Fixture::new();
    let initial = f.snapshot();
    let edit = json!({"command":"apply","request_key":"composed","base":initial["base"],"gain_centibels":-600,"trim":{"start_millis":10,"end_millis":90},"fades":{"in_millis":10,"out_millis":20}});
    let saved = f.send(edit.clone());
    assert_eq!(saved["ok"], true, "{saved}");
    let snapshot = f.snapshot();
    assert_eq!(snapshot["saved_graph"]["trim_start_millis"], 10);
    assert_eq!(snapshot["saved_graph"]["trim_end_millis"], 90);
    assert_eq!(snapshot["saved_graph"]["fade_out_millis"], 20);
    let invalid = f.send(json!({"command":"apply","request_key":"too-short","base":saved["base"],"gain_centibels":-300,"trim":{"start_millis":0,"end_millis":10}}));
    assert_eq!(invalid["ok"], false);
    assert_eq!(f.snapshot()["base"], saved["base"]);
    let gain_only = f.send(json!({"command":"apply","request_key":"gain-only","base":saved["base"],"gain_centibels":-300}));
    assert_eq!(gain_only["ok"], true);
    let graph = f.snapshot()["saved_graph"].clone();
    assert_eq!(graph["trim_start_millis"], 10);
    assert_eq!(graph["fade_out_millis"], 20);
    assert_eq!(f.send(edit), saved);
    let changed_together = f.send(json!({"command":"apply","request_key":"short-valid","base":gain_only["base"],"gain_centibels":-300,"trim":{"start_millis":0,"end_millis":10},"fades":{"in_millis":0,"out_millis":0}}));
    assert_eq!(changed_together["ok"], true, "{changed_together}");
    let preview = f.send(json!({"command":"preview","base":changed_together["base"],"gain_centibels":-100,"trim":{"start_millis":20,"end_millis":80},"fades":{"in_millis":5,"out_millis":6}}));
    assert_eq!(
        preview["internal_render_job"]["controls"]["trim_start_millis"],
        20
    );
    assert_eq!(
        preview["internal_render_job"]["controls"]["identity_timeline"],
        true
    );
    assert_eq!(f.snapshot()["base"], changed_together["base"]);
}

#[test]
fn discovered_gain_bounds_and_command_effects_match_the_actual_validator() {
    let f = Fixture::new();
    let contract: Value = serde_json::from_str(&capabilities()).unwrap();
    assert_eq!(f.send(json!({"command":"capabilities"})), contract);
    assert_eq!(contract["discovery_creates_session"], false);
    assert_eq!(
        contract["command_contracts"]["validate"]["effect"],
        "read_only"
    );
    assert_eq!(
        contract["command_contracts"]["preview"]["authored_revision_appended"],
        false
    );
    let minimum = contract["parameter_contracts"]["gain_centibels"]["minimum"]
        .as_i64()
        .unwrap();
    let maximum = contract["parameter_contracts"]["gain_centibels"]["maximum"]
        .as_i64()
        .unwrap();
    let base = f.snapshot()["base"].clone();
    for (gain, valid) in [
        (minimum - 1, false),
        (minimum, true),
        (maximum, true),
        (maximum + 1, false),
    ] {
        let result = f.send(json!({"command":"validate","base":base,"gain_centibels":gain}));
        assert_eq!(result["ok"], valid, "{gain}: {result}");
    }
    assert_eq!(f.snapshot()["base"], base);
}

#[test]
fn validation_plans_combined_edits_without_catalog_or_preview_writes() {
    let f = Fixture::new();
    let original = f.snapshot();
    let database = fs::read(f.root.join("catalog.sqlite")).unwrap();
    let plan = json!({"command":"validate","base":original["base"],"gain_centibels":-600,
        "trim":{"start_millis":10,"end_millis":90},"fades":{"in_millis":10,"out_millis":20}});
    let result = f.send(plan.clone());
    assert_eq!(result["ok"], true, "{result}");
    assert_eq!(result["render_checked"], false);
    assert_eq!(result["authored_revision_appended"], false);
    assert_eq!(result["planned_output_duration_millis"], 80);
    assert_eq!(result["controls"]["trim"], plan["trim"]);
    assert_eq!(result["controls"]["fades"], plan["fades"]);
    assert_eq!(result["would_change_graph"], true);
    assert!(result.get("output_path").is_none());
    assert_eq!(f.send(plan.clone()), result);
    let mut invalid = plan.clone();
    invalid["trim"]["end_millis"] = json!(20);
    assert_eq!(f.send(invalid)["ok"], false);
    let mut negative = plan.clone();
    negative["fades"]["in_millis"] = json!(-1);
    assert_eq!(f.send(negative)["ok"], false);
    let mut forged = plan;
    forged["base"]["graph_hash_blake3"] = json!("0".repeat(64));
    let rejected = f.send(forged);
    assert_eq!(rejected["error"]["code"], "base_conflict");
    assert_eq!(rejected["current_base"], original["base"]);
    let unchanged =
        f.send(json!({"command":"validate","base":original["base"],"gain_centibels":0}));
    assert_eq!(unchanged["would_change_graph"], false);
    assert_eq!(
        unchanged["proposed_graph_hash_blake3"],
        original["base"]["graph_hash_blake3"]
    );
    assert_eq!(f.snapshot(), original);
    assert_eq!(fs::read(f.root.join("catalog.sqlite")).unwrap(), database);
    assert!(!f.root.join("cache/tool-previews").exists());
}

#[test]
fn reviewed_graph_guard_rejects_parameter_drift_and_keeps_exact_retry_authority() {
    let f = Fixture::new();
    let original = f.snapshot();
    let parameters = json!({"command":"validate","base":original["base"],"gain_centibels":-600,
        "trim":{"start_millis":10,"end_millis":90},"fades":{"in_millis":10,"out_millis":20}});
    let plan = f.send(parameters.clone());
    assert_eq!(plan["ok"], true);
    let mut apply = parameters;
    apply["command"] = json!("apply");
    apply["request_key"] = json!("reviewed");
    apply["expected_graph_hash_blake3"] = plan["proposed_graph_hash_blake3"].clone();
    let mut drift = apply.clone();
    drift["gain_centibels"] = json!(-300);
    let rejected = f.send(drift);
    assert_eq!(rejected["error"]["code"], "reviewed_graph_conflict");
    assert_eq!(f.snapshot(), original);
    assert!(
        f.session
            .catalog()
            .with_transaction(|tx| echo_catalog::editor_tool_receipt(tx, "reviewed"))
            .unwrap()
            .is_none()
    );
    let saved = f.send(apply.clone());
    assert_eq!(saved["ok"], true, "{saved}");
    assert_eq!(
        saved["base"]["graph_hash_blake3"],
        plan["proposed_graph_hash_blake3"]
    );
    assert_eq!(
        f.snapshot()["edit_context"]["current_controls"],
        plan["controls"]
    );
    let later = f.send(
        json!({"command":"apply","request_key":"later","base":saved["base"],"gain_centibels":-100}),
    );
    assert_eq!(later["ok"], true);
    assert_eq!(f.send(apply.clone()), saved);
    let reopened = open(&f.root, "").unwrap();
    let repeated: Value = serde_json::from_str(&request(&reopened, &apply.to_string())).unwrap();
    assert_eq!(repeated, saved);
    let mut conflicting = apply;
    conflicting["expected_graph_hash_blake3"] = json!("0".repeat(64));
    assert_eq!(f.send(conflicting)["error"]["code"], "request_key_conflict");
}

#[test]
fn preview_hash_describes_the_actual_job_graph_and_rejects_wrong_projection() {
    let f = Fixture::new();
    let before = f.snapshot();
    let plan = f.send(json!({"command":"validate","base":before["base"],"gain_centibels":-600}));
    let job = f.send(json!({"command":"preview","base":before["base"],"gain_centibels":-600}))["internal_render_job"].clone();
    let candidate = Path::new(job["destination"].as_str().unwrap())
        .parent()
        .unwrap()
        .join(".echo-tool-preview-proof");
    let bytes = wav(24, 2);
    fs::write(&candidate, &bytes).unwrap();
    let evidence = json!({"sample_rate":48000,"channel_count":2,"bit_depth":24,"frame_count":4800,"size_bytes":bytes.len(),"integrated_lufs":-70.0,"true_peak_dbtp":-70.0,"source_disclosure_comment":job["source_disclosure_comment"]});
    let mut wrong = job.clone();
    wrong["controls"]["identity_timeline"] = json!(false);
    let rejected = publication::finish(
        &f.session,
        &wrong.to_string(),
        candidate.to_str().unwrap(),
        &evidence.to_string(),
        30000,
    )
    .unwrap_err();
    assert!(rejected.message.contains("native timeline projection"));
    assert!(!Path::new(job["destination"].as_str().unwrap()).exists());
    let preview = publication::finish(
        &f.session,
        &job.to_string(),
        candidate.to_str().unwrap(),
        &evidence.to_string(),
        30000,
    )
    .unwrap();
    assert_eq!(
        preview["proposed_graph_hash_blake3"],
        plan["proposed_graph_hash_blake3"]
    );
    assert_eq!(f.snapshot(), before);
}

#[test]
fn validation_exposes_pending_recovery_instead_of_planning_through_it() {
    let f = Fixture::new();
    let original = f.snapshot();
    f.session
        .catalog()
        .with_transaction(|tx| {
            echo_catalog::set_editor_tool_pending_handoff(tx, Some("recover-first"))
        })
        .unwrap();
    let result =
        f.send(json!({"command":"validate","base":original["base"],"gain_centibels":-600}));
    assert_eq!(result["error"]["code"], "pending_handoff");
    let snapshot = f.snapshot();
    assert_eq!(snapshot["edit_context"]["pending_publication"], true);
    assert_eq!(snapshot["pending_handoff_request_key"], "recover-first");
    assert_eq!(snapshot["base"], original["base"]);
}

#[test]
fn unpublished_candidate_deadline_has_the_cancelled_classification() {
    let fixture = Fixture::new();
    let snapshot = fixture.snapshot();
    let destination = fixture.directory.join("deadline.wav");
    let job = fixture.send(json!({"command":"export","base":snapshot["base"],
        "request_key":"deadline","destination":destination}))["internal_render_job"]
        .clone();
    let candidate = fixture.directory.join(".echo-tool-deadline");
    let bytes = wav(24, 2);
    fs::write(&candidate, &bytes).unwrap();
    let evidence = json!({"sample_rate":48000,"channel_count":2,"bit_depth":24,
        "frame_count":4800,"size_bytes":bytes.len(),"integrated_lufs":-70.0,
        "true_peak_dbtp":-70.0,"source_disclosure_comment":job["source_disclosure_comment"]});
    let error = publication::finish(
        &fixture.session,
        &job.to_string(),
        candidate.to_str().unwrap(),
        &evidence.to_string(),
        0,
    )
    .unwrap_err();
    assert!(
        error.message.contains("[render_cancelled]"),
        "{}",
        error.message
    );
    assert!(!destination.exists());
    assert_eq!(fixture.snapshot()["base"], snapshot["base"]);
    assert_eq!(
        fixture.snapshot()["pending_export_request_key"],
        Value::Null
    );
}

#[test]
fn tone_review_receipts_and_omitted_controls_preserve_saved_intent() {
    let f = Fixture::new();
    let initial = f.snapshot();
    let mut eq = initial["edit_context"]["current_controls"]["equalizer"].clone();
    eq["bands"][2]["gain_centibels"] = json!(-600);
    let plan = f.send(json!({"command":"validate","base":initial["base"],"gain_centibels":0,"low_cut_hertz":80,"equalizer":eq}));
    assert_eq!(plan["ok"], true, "{plan}");
    assert_eq!(f.snapshot()["base"], initial["base"]);
    let mut edit = json!({"command":"apply","request_key":"tone","base":initial["base"],"gain_centibels":0,"low_cut_hertz":80,"equalizer":eq,"expected_graph_hash_blake3":plan["proposed_graph_hash_blake3"]});
    edit["low_cut_hertz"] = json!(100);
    assert_eq!(
        f.send(edit.clone())["error"]["code"],
        "reviewed_graph_conflict"
    );
    edit["low_cut_hertz"] = json!(80);
    let saved = f.send(edit.clone());
    assert_eq!(saved["ok"], true, "{saved}");
    assert_eq!(f.send(edit.clone()), saved);
    edit["equalizer"]["enabled"] = json!(false);
    assert_eq!(f.send(edit)["error"]["code"], "request_key_conflict");
    let later = f.send(
        json!({"command":"apply","request_key":"gain","base":saved["base"],"gain_centibels":-100}),
    );
    assert_eq!(later["ok"], true);
    let controls = f.snapshot()["edit_context"]["current_controls"].clone();
    assert_eq!(controls["low_cut_hertz"], 80);
    assert_eq!(controls["equalizer"], eq);
}

#[test]
fn nested_equalizer_fields_are_strict_and_invalid_edits_are_atomic() {
    let f = Fixture::new();
    let before = f.snapshot();
    let valid = json!({"command":"validate","base":before["base"],"gain_centibels":0,"equalizer":before["edit_context"]["current_controls"]["equalizer"]});
    let mut bad = valid.clone();
    bad["equalizer"]["extra"] = json!(1);
    assert_eq!(f.send(bad)["ok"], false);
    let mut bad = valid.clone();
    bad["equalizer"]["bands"][0]["extra"] = json!(1);
    assert_eq!(f.send(bad)["ok"], false);
    for path in ["frequency_hertz", "q_hundredths", "gain_centibels"] {
        let mut bad = valid.clone();
        bad["equalizer"]["enabled"] = json!(false);
        bad["equalizer"]["bands"][0][path] = json!(30000);
        assert_eq!(f.send(bad)["ok"], false);
    }
    let duplicate =
        valid
            .to_string()
            .replacen("\"enabled\":true", "\"enabled\":true,\"enabled\":false", 1);
    assert!(serde_json::from_str::<Request>(&duplicate).is_err());
    let mut bad = valid.clone();
    bad["equalizer"]["bands"].as_array_mut().unwrap().pop();
    assert_eq!(f.send(bad)["ok"], false);
    assert_eq!(f.snapshot(), before);
    assert_eq!(f.send(valid)["ok"], true);
}

#[test]
fn invalid_profiles_and_preview_delivery_fields_leave_state_untouched() {
    let f = Fixture::new();
    let before = f.snapshot();
    let catalog = fs::read(f.root.join("catalog.sqlite")).unwrap();
    for profile in [
        json!({"format":"mp3","sample_rate":96000}),
        json!({"format":"flac24","bitrate_kbps":192}),
        json!({"format":"wav_pcm24","channels":0}),
        json!({"format":"aac_m4a","bitrate_kbps":127}),
        json!({"format":"unknown"}),
    ] {
        let result = f.send(json!({"command":"export","request_key":"invalid-profile","base":before["base"],"destination":f.directory.join("new.wav"),"profile":profile}));
        assert_eq!(result["ok"], false, "{result}");
    }
    let wrong_extension = f.send(json!({"command":"export","request_key":"wrong-extension","base":before["base"],"destination":f.directory.join("new.mp3"),"profile":{"format":"wav_pcm24"}}));
    assert_eq!(wrong_extension["ok"], false);
    let preview = f.send(json!({"command":"preview","base":before["base"],"gain_centibels":0,"profile":{"format":"mp3"}}));
    assert_eq!(preview["ok"], false);
    assert_eq!(f.snapshot()["base"], before["base"]);
    assert_eq!(fs::read(f.root.join("catalog.sqlite")).unwrap(), catalog);
    assert!(!f.root.join("cache/tool-previews").exists());
    assert!(!f.directory.join("new.wav").exists());
}

#[test]
fn forged_native_precision_is_rejected_before_receipt_or_publication() {
    let f = Fixture::new();
    let base = f.snapshot()["base"].clone();
    let destination = f.directory.join("precision.wav");
    let export = json!({"command":"export","request_key":"precision","base":base,"destination":destination,"profile":{"format":"wav_pcm24"}});
    let job = f.send(export)["internal_render_job"].clone();
    assert!(job.is_object(), "{job}");
    let candidate = f.directory.join(".echo-tool-forged-precision.wav");
    let bytes = wav(16, 2);
    fs::write(&candidate, &bytes).unwrap();
    let evidence = json!({"sample_rate":48000,"channel_count":2,"bit_depth":24,"frame_count":4800,"size_bytes":bytes.len(),"integrated_lufs":-70.0,"true_peak_dbtp":-70.0,"source_disclosure_comment":job["source_disclosure_comment"]});
    assert!(
        publication::finish(
            &f.session,
            &job.to_string(),
            candidate.to_str().unwrap(),
            &evidence.to_string(),
            30000
        )
        .is_err()
    );
    assert!(!destination.exists());
    assert_eq!(fs::read(&candidate).unwrap(), bytes);
    assert_eq!(f.snapshot()["base"], base);
    f.session
        .catalog()
        .with_transaction(|tx| {
            assert!(echo_catalog::editor_tool_pending_export(tx)?.is_none());
            assert!(echo_catalog::editor_tool_receipt(tx, "precision")?.is_none());
            Ok::<_, CatalogError>(())
        })
        .unwrap();
}

#[test]
fn native_meter_receipts_replay_exactly_before_and_after_restart() {
    let f = Fixture::new();
    // The actual Qt PCM16 delivery exposed a one-ULP decimal-parser drift here.
    let payload = json!({"ok":true,"command":"export","audio":{
        "true_peak_dbtp":-20.935_223_f32,
        "integrated_lufs":-23.845_32_f32
    }});
    let hash = "a".repeat(64);
    f.session
        .catalog()
        .with_transaction(|tx| {
            store(tx, "native-meter", &hash, &payload)?;
            assert_eq!(receipt(tx, "native-meter", &hash)?, Some(payload.clone()));
            Ok::<_, SessionError>(())
        })
        .unwrap();
    let reopened = open(&f.root, "").unwrap();
    reopened
        .catalog()
        .with_transaction(|tx| {
            assert_eq!(receipt(tx, "native-meter", &hash)?, Some(payload.clone()));
            Ok::<_, SessionError>(())
        })
        .unwrap();
}

fn tool_segment(start: u64, end: u64, state: &str) -> Value {
    json!({"source_start_millis":start,"source_end_millis":end,"state":state,
        "gain_centibels":0,"fade_in_millis":0,"fade_out_millis":0,
        "fade_in_curve":"linear","fade_out_curve":"linear","gap_after_millis":0})
}

#[test]
fn segments_are_reviewed_saved_preserved_and_atomically_replaced_with_trim() {
    let f = Fixture::new();
    let initial = f.snapshot();
    let catalog = fs::read(f.root.join("catalog.sqlite")).unwrap();
    let mut hidden = tool_segment(0, 20, "hidden");
    hidden["gap_after_millis"] = json!(5);
    let mut audible = tool_segment(20, 60, "audible");
    audible["gain_centibels"] = json!(-100);
    audible["fade_in_millis"] = json!(5);
    audible["fade_out_millis"] = json!(10);
    audible["fade_in_curve"] = json!("smooth");
    audible["fade_out_curve"] = json!("equal_power");
    let segments = json!([hidden, audible, tool_segment(60, 100, "muted")]);
    let plan = f.send(
        json!({"command":"validate","base":initial["base"],"gain_centibels":0,"segments":segments}),
    );
    assert_eq!(plan["ok"], true, "{plan}");
    assert_eq!(plan["planned_output_duration_millis"], 85);
    assert_eq!(plan["controls"]["segments"], segments);
    assert_eq!(fs::read(f.root.join("catalog.sqlite")).unwrap(), catalog);
    let preview = f.send(
        json!({"command":"preview","base":initial["base"],"gain_centibels":0,"segments":segments}),
    );
    assert_eq!(
        preview["internal_render_job"]["controls"]["segments"],
        segments
    );
    assert_eq!(
        preview["internal_render_job"]["controls"]["identity_timeline"],
        false
    );
    let mut edit = json!({"command":"apply","request_key":"segments","base":initial["base"],"gain_centibels":0,
        "segments":segments,"expected_graph_hash_blake3":plan["proposed_graph_hash_blake3"]});
    edit["segments"][1]["fade_in_curve"] = json!("equal_power");
    assert_eq!(
        f.send(edit.clone())["error"]["code"],
        "reviewed_graph_conflict"
    );
    assert_eq!(f.snapshot()["base"], initial["base"]);
    edit["segments"][1]["fade_in_curve"] = json!("smooth");
    let saved = f.send(edit.clone());
    assert_eq!(saved["ok"], true, "{saved}");
    assert_eq!(f.send(edit.clone()), saved);
    let snapshot = f.snapshot();
    assert_eq!(
        snapshot["edit_context"]["current_controls"]["segments"],
        segments
    );
    let preserved = f.send(
        json!({"command":"validate","base":saved["base"],"gain_centibels":-200,"low_cut_hertz":80}),
    );
    assert_eq!(preserved["controls"]["segments"], segments);
    let trim = json!({"start_millis":20,"end_millis":90});
    let incomplete = f.send(json!({"command":"apply","request_key":"trim-only","base":saved["base"],"gain_centibels":0,"trim":trim}));
    assert_eq!(incomplete["ok"], false);
    assert_eq!(f.snapshot()["base"], saved["base"]);
    let replacement = json!([
        tool_segment(20, 50, "audible"),
        tool_segment(50, 90, "muted")
    ]);
    let combined = f.send(
        json!({"command":"apply","request_key":"trim-and-segments","base":saved["base"],
        "gain_centibels":0,"trim":trim,"segments":replacement}),
    );
    assert_eq!(combined["ok"], true, "{combined}");
    assert_eq!(
        f.snapshot()["edit_context"]["current_controls"]["segments"],
        replacement
    );
    assert_eq!(f.send(edit), saved);
}

#[test]
fn lost_native_timeline_projection_cannot_publish_identity_audio() {
    let f = Fixture::new();
    let initial = f.snapshot();
    let segments = json!([
        tool_segment(0, 20, "hidden"),
        tool_segment(20, 100, "audible")
    ]);
    let plan = f.send(
        json!({"command":"validate","base":initial["base"],"gain_centibels":0,"segments":segments}),
    );
    let job = f.send(
        json!({"command":"preview","base":initial["base"],"gain_centibels":0,"segments":segments}),
    )["internal_render_job"]
        .clone();
    let candidate = Path::new(job["destination"].as_str().unwrap())
        .parent()
        .unwrap()
        .join(".echo-tool-segment-proof");
    let bytes = wav(24, 2);
    fs::write(&candidate, &bytes).unwrap();
    let mut evidence = json!({"sample_rate":48000,"channel_count":2,"bit_depth":24,"frame_count":4800,
        "size_bytes":bytes.len(),"integrated_lufs":-70.0,"true_peak_dbtp":-70.0,
        "source_disclosure_comment":job["source_disclosure_comment"]});
    let error = publication::finish(
        &f.session,
        &job.to_string(),
        candidate.to_str().unwrap(),
        &evidence.to_string(),
        30000,
    )
    .unwrap_err();
    assert!(error.message.contains("native duration"), "{error:?}");
    assert!(!Path::new(job["destination"].as_str().unwrap()).exists());
    assert_eq!(fs::read(&candidate).unwrap(), bytes);
    let mut shortened = bytes[..44 + 3840 * 6].to_vec();
    let data_bytes = 3840_u32 * 6;
    shortened[4..8].copy_from_slice(&(36 + data_bytes).to_le_bytes());
    shortened[40..44].copy_from_slice(&data_bytes.to_le_bytes());
    fs::write(&candidate, &shortened).unwrap();
    evidence["frame_count"] = json!(3840);
    evidence["size_bytes"] = json!(shortened.len());
    let published = publication::finish(
        &f.session,
        &job.to_string(),
        candidate.to_str().unwrap(),
        &evidence.to_string(),
        30000,
    )
    .unwrap();
    assert_eq!(
        published["proposed_graph_hash_blake3"],
        plan["proposed_graph_hash_blake3"]
    );
    assert_eq!(f.snapshot()["base"], initial["base"]);
}

#[test]
fn complete_maximum_timeline_pending_job_fits_the_durable_receipt_envelope() {
    // Serialization/storage only: never render the hourly regions or gaps.
    let f = Fixture::new();
    let base = f.snapshot()["base"].clone();
    let value = f.send(
        json!({"command":"export","request_key":"max-job","base":base,
        "destination":f.directory.join("boundary.wav")}),
    );
    let mut job: RenderJob = serde_json::from_value(value["internal_render_job"].clone()).unwrap();
    let timeline = echo_domain::EditTimeline::new(
        0,
        128 * 3_600_000,
        (0..128_u64)
            .map(|index| {
                echo_domain::EditSegment::new(
                    index * 3_600_000,
                    (index + 1) * 3_600_000,
                    echo_domain::EditSegmentState::Audible,
                    -2400,
                    1_800_000,
                    1_800_000,
                    echo_domain::FadeCurves::new(
                        echo_domain::FadeCurve::EqualPower,
                        echo_domain::FadeCurve::EqualPower,
                    ),
                    3_600_000,
                )
                .unwrap()
            })
            .collect(),
    )
    .unwrap();
    let controls = job.controls.as_mut().unwrap();
    controls.trim_end_millis = timeline.trim_end_millis();
    controls.identity_timeline = false;
    controls.segments = Some(timeline::from_domain(&timeline));
    let pending = protocol::PendingExport {
        candidate_path: f
            .directory
            .join(".echo-tool-boundary.wav")
            .to_string_lossy()
            .into_owned(),
        candidate_hash_blake3: "a".repeat(64),
        evidence: protocol::AudioEvidence {
            sample_rate: 48000,
            channel_count: 2,
            bit_depth: 24,
            frame_count: timeline.output_duration_millis() * 48,
            size_bytes: 0,
            integrated_lufs: -70.0,
            true_peak_dbtp: -70.0,
            source_disclosure_comment: job.source_disclosure_comment.clone(),
        },
        job,
    };
    let value = json!({"status":"prepared","pending":pending});
    let payload = serde_json::to_vec(&value).unwrap();
    assert!(
        payload.len() > 32_768,
        "fixture must expose the old receipt limit: {}",
        payload.len()
    );
    assert!(payload.len() < 128 * 1024);
    f.session
        .catalog()
        .with_transaction(|tx| {
            store(tx, "max-job", &"a".repeat(64), &value)?;
            assert_eq!(
                receipt(tx, "max-job", &"a".repeat(64))?,
                Some(value.clone())
            );
            Ok::<_, SessionError>(())
        })
        .unwrap();
    let decoded: protocol::PendingExport =
        serde_json::from_value(value["pending"].clone()).unwrap();
    assert_eq!(
        decoded.job.controls.unwrap().segments.unwrap(),
        timeline::from_domain(&timeline)
    );
}
