use super::*;

#[test]
fn opening_audio_is_isolated_and_never_enqueues_library_analysis() {
    let base =
        std::env::temp_dir().join(format!("echo-editor-session-test-{}", uuid::Uuid::new_v4()));
    fs::create_dir_all(&base).unwrap();
    let original = base.join("tone.wav");
    let mut wave = Vec::new();
    let length = 4800_u32 * 2;
    wave.extend(b"RIFF");
    wave.extend((36 + length).to_le_bytes());
    wave.extend(b"WAVEfmt ");
    wave.extend(16_u32.to_le_bytes());
    wave.extend(1_u16.to_le_bytes());
    wave.extend(1_u16.to_le_bytes());
    wave.extend(48000_u32.to_le_bytes());
    wave.extend(96000_u32.to_le_bytes());
    wave.extend(2_u16.to_le_bytes());
    wave.extend(16_u16.to_le_bytes());
    wave.extend(b"data");
    wave.extend(length.to_le_bytes());
    wave.resize(44 + length as usize, 0);
    fs::write(&original, &wave).unwrap();
    let root = base.join("session");
    let id = import(&root, &original).unwrap();
    assert_eq!(import(&root, &original).unwrap(), id);
    let session = open(&root).unwrap();
    assert!(session.start_workers("").is_err());
    assert!(session.queue_scans().is_err());
    assert!(session.add_root("/").is_err());
    session
        .catalog
        .with_transaction(|tx| {
            for table in ["jobs", "scan_roots", "analysis_records"] {
                assert_eq!(
                    tx.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r
                        .get::<_, i64>(0))?,
                    0
                );
            }
            let path: String = tx.query_row("SELECT path FROM assets", [], |r| r.get(0))?;
            assert!(!Path::new(&path).is_absolute());
            assert_eq!(fs::read(root.join(path)).unwrap(), wave);
            Ok::<_, echo_catalog::CatalogError>(())
        })
        .unwrap();
    assert_eq!(fs::read(original).unwrap(), wave);
    drop(session);
    fs::remove_dir_all(base).unwrap();
}

#[test]
fn independent_entry_rejects_a_library_catalog_before_mutating_it() {
    let root = std::env::temp_dir().join(format!(
        "echo-library-isolation-test-{}",
        uuid::Uuid::new_v4()
    ));
    drop(echo_catalog::open_catalog(&root.join("catalog.sqlite")).unwrap());
    let before = fs::read(root.join("catalog.sqlite")).unwrap();
    assert!(open(&root).is_err());
    assert!(timeline_view(&root).is_err());
    assert!(checkpoint_timeline_view(&root, "{}").is_err());
    assert_eq!(before, fs::read(root.join("catalog.sqlite")).unwrap());
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn optional_timeline_view_survives_private_reopen_and_portable_save() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path().join("private");
    drop(open(&root).unwrap());
    assert!(timeline_view(&root).unwrap().is_empty());

    let view = r#"{"assemblyId":"interview","revisionId":7,"playhead":2698800}"#;
    checkpoint_timeline_view(&root, view).unwrap();
    drop(open(&root).unwrap());
    assert_eq!(timeline_view(&root).unwrap(), view);
    assert!(
        checkpoint_timeline_view(&root, &"字".repeat(TIMELINE_VIEW_MAX_BYTES / 3 + 1)).is_err()
    );
    assert_eq!(timeline_view(&root).unwrap(), view);

    let project = temp.path().join("Interview.wave");
    crate::editor_project::save(&root, &project).unwrap();
    let reopened = temp.path().join("reopened");
    crate::editor_project::open(&project, &reopened).unwrap();
    assert_eq!(timeline_view(&reopened).unwrap(), view);

    Connection::open(reopened.join("catalog.sqlite"))
        .unwrap()
        .execute(
            "UPDATE catalog_meta SET value = ?1 WHERE key = ?2",
            params!["a".repeat(TIMELINE_VIEW_MAX_BYTES + 1), TIMELINE_VIEW_KEY],
        )
        .unwrap();
    assert!(timeline_view(&reopened).unwrap().is_empty());
}
