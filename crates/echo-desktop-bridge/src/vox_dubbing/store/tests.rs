use super::*;
#[test]
fn no_clobber_and_task_lock_are_real() {
    let dir = std::env::temp_dir().join(format!("wave-task-lock-{}", Uuid::new_v4()));
    private_dir(&dir).unwrap();
    let path = dir.join("result.json");
    publish(&path, b"first").unwrap();
    assert!(publish(&path, b"second").is_err());
    assert_eq!(fs::read(path).unwrap(), b"first");
    let guard = lock(&dir).unwrap();
    assert!(lock(&dir).is_err());
    drop(guard);
    drop(lock(&dir).unwrap());
    fs::remove_dir_all(dir).unwrap();
}
