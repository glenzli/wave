use super::*;
fn input(path: &str) -> SourceInput {
    SourceInput {
        asset_id: path.into(),
        path: path.into(),
        expected_size: 3,
        adjustment: SavedAdjustmentSummary::from_saved(Some(1500), None),
    }
}
#[test]
fn metadata_diagnostics_are_conservative_and_do_not_repair_sources_or_locks() {
    let root =
        std::env::temp_dir().join(format!("echo-editor-diagnostics-{}", uuid::Uuid::now_v7()));
    fs::create_dir_all(root.join("directory.wav")).unwrap();
    fs::write(root.join("present.wav"), b"abc").unwrap();
    fs::write(root.join("changed.wav"), b"abcd").unwrap();
    fs::write(root.join("session.lock"), b"uninterpreted lock contents").unwrap();
    let result = observe(
        &root,
        vec![
            input("present.wav"),
            input("changed.wav"),
            input("missing.wav"),
            input("directory.wav"),
            input("../outside.wav"),
        ],
    );
    assert_eq!(result.lock_file_observation, "present");
    assert_eq!(
        result.sources.iter().map(|s| s.status).collect::<Vec<_>>(),
        vec![
            SourceStatus::PresentUnverified,
            SourceStatus::SizeMismatch,
            SourceStatus::Missing,
            SourceStatus::NotRegularFile,
            SourceStatus::OutsideSession
        ]
    );
    assert_eq!(
        result.sources[0].saved_adjustment.trim_end_millis,
        Some(1500)
    );
    assert_eq!(result.to_json()["session_owner_state"], "unknown");
    assert_eq!(result.to_json()["source_bytes_verified"], false);
    assert_eq!(
        fs::read(root.join("session.lock")).unwrap(),
        b"uninterpreted lock contents"
    );
    assert!(!root.join("missing.wav").exists());
    // A changed file of the same length is deliberately never certified as unchanged.
    fs::write(root.join("present.wav"), b"xyz").unwrap();
    assert_eq!(
        observe(&root, vec![input("present.wav")]).sources[0].status,
        SourceStatus::PresentUnverified
    );
    fs::remove_file(root.join("session.lock")).unwrap();
    assert_eq!(observe(&root, vec![]).lock_file_observation, "not_observed");
    assert!(!root.join("session.lock").exists());
    fs::remove_dir_all(root).unwrap();
}
#[cfg(unix)]
#[test]
fn source_aliases_cannot_be_treated_as_private_session_media() {
    let root = std::env::temp_dir().join(format!(
        "echo-editor-diagnostic-alias-{}",
        uuid::Uuid::now_v7()
    ));
    fs::create_dir_all(root.join("session")).unwrap();
    fs::write(root.join("outside.wav"), b"abc").unwrap();
    std::os::unix::fs::symlink(root.join("outside.wav"), root.join("session/alias.wav")).unwrap();
    let observed = observe(
        &root.join("session"),
        vec![
            input("alias.wav"),
            input(root.join("outside.wav").to_str().unwrap()),
        ],
    );
    assert!(
        observed
            .sources
            .iter()
            .all(|s| s.status == SourceStatus::OutsideSession && s.observed_size_bytes.is_none())
    );
    assert_eq!(fs::read(root.join("outside.wav")).unwrap(), b"abc");
    fs::remove_dir_all(root).unwrap();
}
