use super::*;
use serde_json::{Value, json};

struct Fixture {
    directory: std::path::PathBuf,
    source: std::path::PathBuf,
    project: std::path::PathBuf,
    session: LibrarySession,
}
impl Fixture {
    fn new() -> Self {
        let directory =
            std::env::temp_dir().join(format!("echo-project-intake-{}", uuid::Uuid::new_v4()));
        fs::create_dir(&directory).unwrap();
        let audio = directory.join("original.wav");
        // 100 ms, 48 kHz, mono PCM16. No user material or inference.
        let mut wav = b"RIFF".to_vec();
        wav.extend(9636_u32.to_le_bytes());
        wav.extend(b"WAVEfmt ");
        wav.extend(16_u32.to_le_bytes());
        wav.extend(1_u16.to_le_bytes());
        wav.extend(1_u16.to_le_bytes());
        wav.extend(48000_u32.to_le_bytes());
        wav.extend(96000_u32.to_le_bytes());
        wav.extend(2_u16.to_le_bytes());
        wav.extend(16_u16.to_le_bytes());
        wav.extend(b"data");
        wav.extend(9600_u32.to_le_bytes());
        wav.resize(9644, 0);
        fs::write(&audio, wav).unwrap();
        let source = directory.join("human-session");
        crate::editor_session::import(&source, &audio).unwrap();
        let session = crate::editor_session::open(&source).unwrap();
        let project = directory.join("human.echo");
        let fixture = Self {
            directory,
            source,
            project,
            session,
        };
        fixture.gain(-600);
        fixture.save();
        fixture
    }
    fn gain(&self, gain: i16) {
        self.session
            .catalog()
            .with_transaction(|tx| {
                let asset = echo_catalog::list_assets(tx)?.remove(0);
                let graph = echo_domain::AdjustmentGraph::identity(100)
                    .unwrap()
                    .with_gain_centibels(gain)
                    .unwrap();
                echo_catalog::record_adjustment_graph(tx, asset.id, graph, 1)?;
                Ok::<_, echo_catalog::CatalogError>(())
            })
            .unwrap();
    }
    fn save(&self) {
        editor_project::save(&self.source, &self.project).unwrap();
    }
    fn hash(&self) -> String {
        echo_core::hash_file(&self.project).unwrap().to_string()
    }
    fn root(&self, name: &str) -> std::path::PathBuf {
        let root = self.directory.join(name);
        fs::create_dir(&root).unwrap();
        fs::write(root.join("session.lock"), b"owned host lock").unwrap();
        root
    }
    fn open(&self, root: &Path, hash: &str) -> Result<Box<LibrarySession>, String> {
        open(root, &self.project, hash, &uuid::Uuid::new_v4().to_string())
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.directory);
    }
}
fn snapshot(session: &LibrarySession) -> Value {
    let value: Value =
        serde_json::from_str(&super::super::request(session, r#"{"command":"snapshot"}"#)).unwrap();
    assert_eq!(value["ok"], true, "{value}");
    value
}
fn rejection(result: Result<Box<LibrarySession>, String>) -> String {
    match result {
        Err(error) => error,
        Ok(_) => panic!("intake unexpectedly succeeded"),
    }
}

#[test]
fn fixed_saved_state_has_new_identity_and_resumes_without_the_input_project() {
    let f = Fixture::new();
    let hash = f.hash();
    let original_catalog = fs::read(f.source.join("catalog.sqlite")).unwrap();
    let root = f.root("tool");
    let session = f.open(&root, &hash).unwrap();
    let first = snapshot(&session);
    assert_eq!(first["input_project_hash_blake3"], hash);
    assert_eq!(first["saved_graph"]["gain_centibels"], -600);
    assert_eq!(first["session_root"], root.to_str().unwrap());
    assert_eq!(
        fs::read(root.join("session.lock")).unwrap(),
        b"owned host lock"
    );
    assert_eq!(
        fs::read(f.source.join("catalog.sqlite")).unwrap(),
        original_catalog
    );
    assert_eq!(f.hash(), hash);
    let other = f.open(&f.root("separate"), &hash).unwrap();
    let second = snapshot(&other);
    assert_ne!(first["base"]["session_id"], second["base"]["session_id"]);
    for field in [
        "asset_id",
        "content_hash_blake3",
        "adjustment_revision",
        "graph_hash_blake3",
    ] {
        assert_eq!(first["base"][field], second["base"][field]);
    }
    let stale = json!({"command":"apply","request_key":"wrong-session","base":second["base"],"gain_centibels":0});
    let response: Value =
        serde_json::from_str(&super::super::request(&session, &stale.to_string())).unwrap();
    assert_eq!(response["error"]["code"], "base_conflict");
    drop(session);
    fs::remove_file(&f.project).unwrap();
    let reopened = super::super::open(&root, "").unwrap();
    assert_eq!(snapshot(&reopened), first);
}

thread_local! {
    static REPLACE_AFTER_COPY: std::cell::RefCell<Option<std::path::PathBuf>> = const { std::cell::RefCell::new(None) };
}
pub(super) fn after_copy(project: &Path) {
    if let Some(replacement) = REPLACE_AFTER_COPY.with(|value| value.borrow_mut().take()) {
        fs::rename(replacement, project).unwrap();
    }
}

#[test]
fn atomic_gui_save_after_copy_cannot_change_the_selected_input() {
    let f = Fixture::new();
    let selected = f.hash();
    f.gain(-900);
    let newer = f.directory.join("newer.echo");
    editor_project::save(&f.source, &newer).unwrap();
    REPLACE_AFTER_COPY.with(|value| *value.borrow_mut() = Some(newer));
    let session = f.open(&f.root("tool"), &selected).unwrap();
    assert_eq!(snapshot(&session)["saved_graph"]["gain_centibels"], -600);
    assert_ne!(f.hash(), selected);
    let rejected = f.root("stale");
    assert!(rejection(f.open(&rejected, &selected)).contains("project_hash_conflict"));
    assert_eq!(fs::read_dir(&rejected).unwrap().count(), 1);
    let current = f.open(&f.root("current"), &f.hash()).unwrap();
    assert_eq!(snapshot(&current)["saved_graph"]["gain_centibels"], -900);
}

#[test]
fn existing_work_sidecars_and_corrupt_resources_are_preserved_on_rejection() {
    let f = Fixture::new();
    let existing = f.root("existing");
    fs::write(existing.join("foreign"), b"not owned by intake").unwrap();
    assert!(rejection(f.open(&existing, &f.hash())).contains("fresh locked"));
    assert_eq!(
        fs::read(existing.join("foreign")).unwrap(),
        b"not owned by intake"
    );
    let before = f.hash();
    for suffix in ["-journal", "-wal", "-shm"] {
        let sidecar = f.project.with_file_name(format!("human.echo{suffix}"));
        fs::write(&sidecar, b"foreign recovery state").unwrap();
        let root = f.root(suffix);
        assert!(rejection(f.open(&root, &before)).contains("project_recovery_required"));
        assert_eq!(fs::read(&sidecar).unwrap(), b"foreign recovery state");
        assert_eq!(f.hash(), before);
        fs::remove_file(sidecar).unwrap();
    }
    let db = rusqlite::Connection::open(&f.project).unwrap();
    db.execute(
        "UPDATE editor_project_chunks SET data=x'0000' WHERE path LIKE 'media/%'",
        [],
    )
    .unwrap();
    drop(db);
    let corrupt = f.hash();
    let root = f.root("corrupt");
    assert!(rejection(f.open(&root, &corrupt)).contains("integrity"));
    assert_eq!(fs::read_dir(root).unwrap().count(), 1);
    assert_eq!(f.hash(), corrupt);
}

#[test]
fn projects_with_active_or_archived_assemblies_and_private_receipts_are_rejected() {
    for mode in [
        "active", "archived", "receipt", "identity", "pending", "multiple",
    ] {
        let f = Fixture::new();
        if mode == "active" || mode == "archived" {
            let id = f
                .session
                .catalog()
                .with_transaction(|tx| echo_catalog::list_assets(tx))
                .unwrap()[0]
                .id
                .to_string();
            let assembly = f
                .session
                .create_sound_assembly("Human mix", &[id], 0)
                .unwrap();
            if mode == "archived" {
                f.session
                    .archive_sound_assembly(&assembly.assembly_id)
                    .unwrap();
            }
        } else if mode == "multiple" {
            let second = f.directory.join("second.wav");
            let mut bytes = fs::read(f.directory.join("original.wav")).unwrap();
            bytes[50] = 1;
            fs::write(&second, bytes).unwrap();
            crate::editor_session::import(&f.source, &second).unwrap();
        } else if mode == "identity" {
            f.session
                .catalog()
                .with_transaction(|tx| {
                    echo_catalog::initialize_editor_tool_identity(
                        tx,
                        &uuid::Uuid::new_v4().to_string(),
                    )
                })
                .unwrap();
        } else if mode == "pending" {
            f.session
                .catalog()
                .with_transaction(|tx| {
                    echo_catalog::set_editor_tool_pending_export(tx, Some("old"))
                })
                .unwrap();
        } else {
            f.session
                .catalog()
                .with_transaction(|tx| {
                    echo_catalog::store_editor_tool_receipt(
                        tx,
                        "old",
                        &echo_catalog::EditorToolReceipt {
                            request_hash: "a".repeat(64),
                            payload_json: "{}".into(),
                        },
                    )
                })
                .unwrap();
        }
        f.save();
        let hash = f.hash();
        let root = f.root("rejected");
        let error = rejection(f.open(&root, &hash));
        assert!(
            error.contains("unsupported_project_scope"),
            "{mode}: {error}"
        );
        assert_eq!(fs::read_dir(root).unwrap().count(), 1);
        assert_eq!(f.hash(), hash);
    }
}

#[test]
fn failed_input_evidence_transaction_leaves_no_resumable_root() {
    let f = Fixture::new();
    f.session.catalog().with_transaction(|tx| {
        tx.execute_batch("CREATE TRIGGER reject_input_evidence BEFORE INSERT ON catalog_meta WHEN NEW.key='editor_tool_v1/input_project_hash_blake3' BEGIN SELECT RAISE(ABORT,'injected input evidence failure'); END")?;
        Ok::<_, echo_catalog::CatalogError>(())
    }).unwrap();
    f.save();
    let hash = f.hash();
    let root = f.root("failed");
    assert!(rejection(f.open(&root, &hash)).contains("injected input evidence"));
    assert_eq!(fs::read_dir(&root).unwrap().count(), 1);
    assert!(super::super::open(&root, "").is_err());
    assert_eq!(f.hash(), hash);
}
