use super::*;
use echo_domain::{AdjustmentEffects, AdjustmentGraph, FadeCurves};

struct Fixture {
    directory: PathBuf,
    input: PathBuf,
    root: PathBuf,
}
impl Fixture {
    fn new() -> Self {
        let directory =
            std::env::temp_dir().join(format!("echo-headless-{}", uuid::Uuid::new_v4()));
        fs::create_dir(&directory).unwrap();
        let directory = directory.canonicalize().unwrap();
        let input = directory.join("synthetic.wav");
        let frames = 4410_u32;
        let bytes = frames * 2;
        let mut wav = b"RIFF".to_vec();
        wav.extend((36 + bytes).to_le_bytes());
        wav.extend(b"WAVEfmt ");
        wav.extend(16_u32.to_le_bytes());
        wav.extend(1_u16.to_le_bytes());
        wav.extend(1_u16.to_le_bytes());
        wav.extend(44100_u32.to_le_bytes());
        wav.extend(88200_u32.to_le_bytes());
        wav.extend(2_u16.to_le_bytes());
        wav.extend(16_u16.to_le_bytes());
        wav.extend(b"data");
        wav.extend(bytes.to_le_bytes());
        wav.resize(44 + bytes as usize, 0);
        fs::write(&input, wav).unwrap();
        let root = directory.join("session");
        Self {
            directory,
            input,
            root,
        }
    }
    fn create(&self) -> EditingSession {
        EditingSession::open(OpenRequest {
            session_root: self.root.clone(),
            input: SessionInput::Audio {
                source: self.input.clone(),
            },
        })
        .unwrap()
    }
    fn resume(&self) -> Result<EditingSession, EditorError> {
        EditingSession::open(OpenRequest {
            session_root: self.root.clone(),
            input: SessionInput::Resume,
        })
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.directory);
    }
}
fn send(session: &EditingSession, value: Value) -> Value {
    serde_json::from_str(&session.request(&value.to_string())).unwrap()
}

#[test]
fn cli_and_qt_facades_share_the_guard_and_receipts_survive_reopen() {
    let fixture = Fixture::new();
    let cwd = std::env::current_dir().unwrap();
    let session = fixture.create();
    let base = send(&session, json!({"command":"snapshot"}))["base"].clone();
    let request =
        json!({"command":"apply","base":base,"request_key":"first","gain_centibels":-600});
    let receipt = send(&session, request.clone());
    assert_eq!(receipt["ok"], true, "{receipt}");
    assert_eq!(fixture.resume().unwrap_err().code, "session_locked");
    assert!(
        crate::open_editor_tool_session(fixture.root.to_str().unwrap(), "")
            .unwrap_err()
            .contains("[session_locked]")
    );
    drop(session);
    let qt = crate::open_editor_tool_session(fixture.root.to_str().unwrap(), "").unwrap();
    assert_eq!(fixture.resume().unwrap_err().code, "session_locked");
    drop(qt);
    let resumed = fixture.resume().unwrap();
    assert_eq!(send(&resumed, request), receipt);
    assert_eq!(std::env::current_dir().unwrap(), cwd);
    assert!(fixture.root.join(".editor-host.lock").is_file());
}

#[test]
fn gui_roots_are_not_mutated_and_legacy_qt_locks_are_not_stolen() {
    let fixture = Fixture::new();
    editor_session::import(&fixture.root, &fixture.input).unwrap();
    let before = fs::read(fixture.root.join("catalog.sqlite")).unwrap();
    assert!(fixture.resume().is_err());
    assert_eq!(
        fs::read(fixture.root.join("catalog.sqlite")).unwrap(),
        before
    );
    assert!(!fixture.root.join(".editor-host.lock").exists());
    let tool = editor_tools::open(&fixture.root, &uuid::Uuid::new_v4().to_string()).unwrap();
    drop(tool);
    fs::write(fixture.root.join("session.lock"), b"legacy Qt lock").unwrap();
    assert_eq!(fixture.resume().unwrap_err().code, "session_locked");
    assert_eq!(
        fs::read(fixture.root.join("session.lock")).unwrap(),
        b"legacy Qt lock"
    );
}

#[test]
fn unsupported_effects_are_preserved_and_never_silently_rendered() {
    let fixture = Fixture::new();
    let session = fixture.create();
    session
        .session
        .catalog()
        .with_transaction(|tx| {
            let asset = echo_catalog::list_assets(tx)?.remove(0);
            let duration = asset.original.duration_millis.unwrap();
            let graph = AdjustmentGraph::new(
                duration,
                0,
                duration,
                0,
                0,
                AdjustmentEffects::new(FadeCurves::linear(), 0, 100).with_restoration(
                    echo_domain::RestorationSettings {
                        enabled: true,
                        ..echo_domain::RestorationSettings::standard()
                    },
                ),
            )
            .unwrap();
            echo_catalog::record_adjustment_graph(tx, asset.id, graph, 1)?;
            Ok::<_, echo_catalog::CatalogError>(())
        })
        .unwrap();
    let snapshot = send(&session, json!({"command":"snapshot"}));
    let before = fs::read(fixture.root.join("catalog.sqlite")).unwrap();
    for command in [
        json!({"command":"preview","base":snapshot["base"],"gain_centibels":-600}),
        json!({"command":"export","base":snapshot["base"],"request_key":"unsupported","destination":fixture.directory.join("out.wav")}),
    ] {
        let response = send(&session, command);
        assert_eq!(response["error"]["code"], "unsupported_graph", "{response}");
    }
    assert_eq!(send(&session, json!({"command":"snapshot"})), snapshot);
    assert_eq!(
        fs::read(fixture.root.join("catalog.sqlite")).unwrap(),
        before
    );
    assert!(!fixture.directory.join("out.wav").exists());
    let saved = send(
        &session,
        json!({"command":"apply","base":snapshot["base"],"request_key":"keep-effects","gain_centibels":-600}),
    );
    assert_eq!(saved["ok"], true);
    assert_eq!(
        send(&session, json!({"command":"snapshot"}))["saved_graph"]["low_cut_hertz"],
        100
    );
    let handoff = send(
        &session,
        json!({"command":"handoff","base":saved["base"],"request_key":"human","destination":fixture.directory.join("effects.echo")}),
    );
    assert_eq!(handoff["ok"], true, "{handoff}");
}

#[test]
fn original_destination_guards_resolve_project_relative_paths_without_chdir() {
    let fixture = Fixture::new();
    let session = fixture.create();
    let original = session
        .session
        .catalog()
        .with_transaction(|tx| {
            Ok::<_, echo_catalog::CatalogError>(
                echo_catalog::list_assets(tx)?.remove(0).original.path,
            )
        })
        .unwrap();
    assert!(original.is_relative());
    let original = fixture.root.join(original);
    let before = echo_core::hash_file(&original).unwrap();
    let hardlink = fixture.directory.join("alias.wav");
    fs::hard_link(&original, &hardlink).unwrap();
    for target in [&original, &hardlink] {
        let error = session
            .session
            .validate_export_destination(target.to_str().unwrap())
            .unwrap_err();
        assert!(error.message.contains("immutable original"), "{error}");
    }
    assert_eq!(echo_core::hash_file(&original).unwrap(), before);
}
