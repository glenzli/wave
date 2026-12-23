use super::*;
use crate::editor_tools;
use echo_catalog::CatalogError;
use std::path::PathBuf;

struct Fixture {
    directory: PathBuf,
    root: PathBuf,
    session: Box<LibrarySession>,
}
impl Fixture {
    fn new() -> Self {
        let directory =
            std::env::temp_dir().join(format!("echo-tool-handoff-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&directory).unwrap();
        let input = directory.join("original.wav");
        let mut bytes = Vec::new();
        bytes.extend(b"RIFF");
        bytes.extend(9636_u32.to_le_bytes());
        bytes.extend(b"WAVEfmt ");
        bytes.extend(16_u32.to_le_bytes());
        bytes.extend(1_u16.to_le_bytes());
        bytes.extend(1_u16.to_le_bytes());
        bytes.extend(48000_u32.to_le_bytes());
        bytes.extend(96000_u32.to_le_bytes());
        bytes.extend(2_u16.to_le_bytes());
        bytes.extend(16_u16.to_le_bytes());
        bytes.extend(b"data");
        bytes.extend(9600_u32.to_le_bytes());
        bytes.resize(9644, 0);
        fs::write(&input, bytes).unwrap();
        let root = directory.join("session");
        crate::editor_session::import(&root, &input).unwrap();
        let session = editor_tools::open(&root, &uuid::Uuid::new_v4().to_string()).unwrap();
        Self {
            directory,
            root,
            session,
        }
    }
    fn send(&self, value: Value) -> Value {
        serde_json::from_str(&editor_tools::request(&self.session, &value.to_string())).unwrap()
    }
    fn base(&self) -> Value {
        self.send(json!({"command":"snapshot"}))["base"].clone()
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.directory);
    }
}

#[test]
fn portable_copy_keeps_saved_graph_history_and_original_while_replays_remain_private() {
    let f = Fixture::new();
    let initial = f.base();
    let edit = json!({"command":"apply","request_key":"edit","base":initial,"gain_centibels":-600,"trim":{"start_millis":10,"end_millis":90},"fades":{"in_millis":10,"out_millis":20}});
    let saved = f.send(edit.clone());
    assert_eq!(saved["ok"], true, "{saved}");
    let destination = f.directory.join("human.echo");
    let handoff = json!({"command":"handoff","request_key":"copy","base":saved["base"],"destination":destination});
    let delivered = f.send(handoff.clone());
    assert_eq!(delivered["ok"], true, "{delivered}");
    assert_eq!(
        delivered["human_open_arguments"],
        json!(["--project", destination.canonicalize().unwrap()])
    );
    assert_eq!(f.base(), saved["base"]);
    let original = verified_snapshot(&f.session).unwrap();
    let gui_root = f.directory.join("human-session");
    crate::editor_project::open(&destination, &gui_root).unwrap();
    let human = crate::editor_session::open(&gui_root).unwrap();
    human
        .catalog()
        .with_transaction(|tx| {
            assert!(echo_catalog::editor_tool_identity(tx)?.is_none());
            assert!(echo_catalog::editor_tool_receipt(tx, "edit")?.is_none());
            let graph = echo_catalog::latest_adjustment_graph(tx, original.asset.id)?.unwrap();
            assert_eq!(graph.revision_id, original.base.adjustment_revision);
            assert_eq!(graph.graph, original.graph);
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    assert_eq!(
        echo_core::hash_file(&gui_root.join(&original.asset.original.path)).unwrap(),
        original.asset.original.content_hash
    );
    drop(human);
    assert!(editor_tools::open(&gui_root, "").is_err());
    let before = echo_core::hash_file(&destination).unwrap();
    let later = f.send(
        json!({"command":"apply","request_key":"later","base":saved["base"],"gain_centibels":-300}),
    );
    assert_eq!(later["ok"], true);
    assert_eq!(f.send(handoff.clone()), delivered);
    assert_eq!(f.send(edit), saved);
    assert_eq!(echo_core::hash_file(&destination).unwrap(), before);
    let mut conflict = handoff.clone();
    conflict["destination"] = json!(f.directory.join("different.echo"));
    assert_eq!(f.send(conflict)["error"]["code"], "request_key_conflict");
    let mut stale = handoff;
    stale["request_key"] = json!("stale");
    assert_eq!(f.send(stale)["error"]["code"], "base_conflict");
}

#[test]
fn final_receipt_failure_is_reported_and_recovered_once_after_reopen() {
    let f = Fixture::new();
    let base = f.base();
    f.session.catalog().with_transaction(|tx| {
        tx.execute_batch("CREATE TRIGGER reject_handoff_receipt BEFORE UPDATE ON catalog_meta WHEN NEW.key GLOB 'editor_tool_v1/request/*' BEGIN SELECT RAISE(ABORT,'injected handoff receipt failure'); END;")?;
        Ok::<_,CatalogError>(())
    }).unwrap();
    let command = json!({"command":"handoff","request_key":"retry","base":base,"destination":f.directory.join("retry.echo")});
    let partial = f.send(command.clone());
    assert_eq!(partial["status"], "published_unrecorded", "{partial}");
    let candidate = PathBuf::from(partial["candidate_path"].as_str().unwrap());
    assert!(candidate.is_file());
    for blocked in [
        json!({"command":"apply","request_key":"blocked","base":base,"gain_centibels":0}),
        json!({"command":"preview","base":base,"gain_centibels":0}),
        json!({"command":"export","request_key":"export","base":base,"destination":f.directory.join("blocked.wav")}),
        json!({"command":"handoff","request_key":"another","base":base,"destination":f.directory.join("blocked.echo")}),
    ] {
        assert_eq!(f.send(blocked)["error"]["code"], "pending_handoff");
    }
    assert_eq!(f.base(), base);
    f.session
        .catalog()
        .with_transaction(|tx| {
            assert_eq!(
                echo_catalog::editor_tool_pending_handoff(tx)?.as_deref(),
                Some("retry")
            );
            tx.execute_batch("DROP TRIGGER reject_handoff_receipt")?;
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    let reopened = editor_tools::open(&f.root, "").unwrap();
    let delivered: Value =
        serde_json::from_str(&editor_tools::request(&reopened, &command.to_string())).unwrap();
    assert_eq!(delivered["ok"], true, "{delivered}");
    assert!(!candidate.exists());
    assert_eq!(f.send(command), delivered);
    assert_eq!(
        f.send(json!({"command":"snapshot"}))["pending_handoff_request_key"],
        Value::Null
    );
}

#[test]
fn foreign_equal_bytes_do_not_establish_publication_identity() {
    let f = Fixture::new();
    let candidate = f.directory.join("candidate");
    crate::editor_project::save_handoff_candidate(&f.root, &candidate).unwrap();
    let destination = f.directory.join("foreign.echo");
    fs::copy(&candidate, &destination).unwrap();
    let pending = PendingHandoff {
        base: serde_json::from_value(f.base()).unwrap(),
        request_key: "foreign".into(),
        request_hash: "a".repeat(64),
        candidate: candidate.to_str().unwrap().into(),
        destination: destination.to_str().unwrap().into(),
        content_hash_blake3: echo_core::hash_file(&candidate).unwrap().to_string(),
        size_bytes: fs::metadata(&candidate).unwrap().len(),
    };
    f.session
        .catalog()
        .with_transaction(|tx| {
            store(
                tx,
                &pending.request_key,
                &pending.request_hash,
                &json!({"status":"prepared_handoff","pending":pending}),
            )?;
            echo_catalog::set_editor_tool_pending_handoff(tx, Some(&pending.request_key))?;
            Ok::<_, SessionError>(())
        })
        .unwrap();
    assert_eq!(
        publish(&f.session, &pending)["status"],
        "prepared_unresolved"
    );
    assert_eq!(
        fs::read(&candidate).unwrap(),
        fs::read(&destination).unwrap()
    );
    fs::remove_file(&destination).unwrap();
    assert_eq!(publish(&f.session, &pending)["ok"], true);
}

#[test]
fn originals_existing_paths_aliases_and_working_roots_are_never_replaced() {
    let f = Fixture::new();
    let base = f.base();
    let original = verified_snapshot(&f.session).unwrap().path;
    let alias = f.directory.join("original-alias.echo");
    fs::hard_link(&original, &alias).unwrap();
    let foreign = f.directory.join("foreign.echo");
    fs::write(&foreign, b"foreign").unwrap();
    let source_hash = echo_core::hash_file(&original).unwrap();
    for destination in [
        original.clone(),
        alias,
        foreign.clone(),
        f.root.join("inside.echo"),
    ] {
        let response=f.send(json!({"command":"handoff","request_key":"rejected","base":base,"destination":destination}));
        assert_eq!(response["ok"], false, "{response}");
    }
    #[cfg(unix)]
    {
        let link = f.directory.join("symlink.echo");
        std::os::unix::fs::symlink(&original, &link).unwrap();
        assert_eq!(
            f.send(
                json!({"command":"handoff","request_key":"link","base":base,"destination":link})
            )["ok"],
            false
        );
    }
    assert_eq!(echo_core::hash_file(&original).unwrap(), source_hash);
    assert_eq!(fs::read(foreign).unwrap(), b"foreign");
    assert_eq!(f.base(), base);
}

#[test]
fn preparation_failure_never_removes_a_candidate_it_did_not_create() {
    let f = Fixture::new();
    let occupied = f.directory.join("occupied-candidate");
    fs::write(&occupied, b"another writer owns these bytes").unwrap();
    let base = serde_json::from_value(f.base()).unwrap();
    assert!(
        prepare(
            &f.session,
            "occupied",
            &"a".repeat(64),
            &base,
            f.directory.join("unused.echo").to_str().unwrap().into(),
            &occupied
        )
        .is_err()
    );
    assert_eq!(
        fs::read(occupied).unwrap(),
        b"another writer owns these bytes"
    );
    assert_eq!(
        f.send(json!({"command":"snapshot"}))["pending_handoff_request_key"],
        Value::Null
    );
}
