use super::*;

#[test]
fn preview_digest_checks_the_complete_candidate_file() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("preview.wav");
    let mut bytes = vec![42; 256 * 1024];
    bytes.push(23);
    fs::write(&path, &bytes).unwrap();
    let (sha, content) = digests(&path).unwrap();
    assert_eq!(sha, format!("{:x}", Sha256::digest(&bytes)));
    assert_eq!(content, blake3::hash(&bytes).into());
}
