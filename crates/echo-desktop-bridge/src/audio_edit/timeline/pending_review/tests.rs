use super::*;

#[test]
fn review_storage_stays_under_the_private_project_cache() {
    let project = tempfile::tempdir().unwrap();
    let id = Uuid::new_v4().to_string();
    assert!(review_dir(project.path(), &id, false).unwrap().is_none());
    assert!(review_dir(project.path(), "../../media", true).is_err());
    let path = review_dir(project.path(), &id, true).unwrap().unwrap();
    assert_eq!(
        path,
        project.path().join("cache/wave-dialogue-reviews").join(&id)
    );

    let manifest = path.join("review.json");
    publish(&manifest, b"first").unwrap();
    assert_eq!(read_bounded(&manifest, 5).unwrap(), b"first");
    assert!(read_bounded(&manifest, 4).is_err());
    publish(&manifest, b"second").unwrap();
    assert_eq!(fs::read(manifest).unwrap(), b"second");
    assert_eq!(fs::read_dir(path).unwrap().count(), 1);
}

#[cfg(unix)]
#[test]
fn review_storage_refuses_symlinks_for_folders_and_saved_audio() {
    let project = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let id = Uuid::new_v4().to_string();
    let path = review_dir(project.path(), &id, true).unwrap().unwrap();
    let original = outside.path().join("original.wav");
    fs::write(&original, b"original").unwrap();
    std::os::unix::fs::symlink(&original, path.join("take.wav")).unwrap();
    assert!(read_bounded(&path.join("take.wav"), MAX_AUDIO).is_err());

    fs::remove_dir_all(&path).unwrap();
    std::os::unix::fs::symlink(outside.path(), &path).unwrap();
    assert!(review_dir(project.path(), &id, false).is_err());
    assert!(review_dir(project.path(), &id, true).is_err());
    assert_eq!(fs::read(original).unwrap(), b"original");
}
