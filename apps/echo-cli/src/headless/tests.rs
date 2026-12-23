use super::*;
use clap::Parser;

#[test]
fn bounded_transport_drains_large_lines_then_recovers_at_eof() {
    let mut data = vec![b'x'; MAX_REQUEST_BYTES + 100_000];
    data.extend_from_slice(b"\n{\"command\":\"snapshot\"}\nlast");
    let mut input = io::BufReader::with_capacity(7, io::Cursor::new(data));
    assert!(matches!(
        read_frame(&mut input).unwrap(),
        Some(Frame::TooLarge)
    ));
    assert!(
        matches!(read_frame(&mut input).unwrap(), Some(Frame::Bytes(bytes)) if bytes == b"{\"command\":\"snapshot\"}")
    );
    assert!(
        matches!(read_frame(&mut input).unwrap(), Some(Frame::Bytes(bytes)) if bytes == b"last")
    );
    assert!(read_frame(&mut input).unwrap().is_none());
}

#[test]
fn editor_admission_is_explicit_exclusive_and_project_hash_is_paired() {
    use crate::commands::Cli;
    let base = ["wave-cli", "edit", "run", "--session", "/tmp/private"];
    for valid in [
        vec!["--input", "/tmp/audio.wav"],
        vec!["--resume"],
        vec!["--project", "/tmp/project.echo", "--project-hash", "hash"],
    ] {
        assert!(Cli::try_parse_from(base.into_iter().chain(valid)).is_ok());
    }
    for invalid in [
        vec![],
        vec!["--input", "/tmp/a.wav", "--resume"],
        vec!["--project", "/tmp/project.echo"],
        vec!["--resume", "--project-hash", "hash"],
        vec!["--input", "/tmp/a.wav", "--project-hash", "hash"],
    ] {
        assert!(
            Cli::try_parse_from(base.into_iter().chain(invalid.clone())).is_err(),
            "accepted invalid admission: {invalid:?}"
        );
    }
}

#[test]
fn transport_accepts_its_full_bound_and_recovers_after_one_extra_byte() {
    let mut input = io::BufReader::new(io::Cursor::new(
        [
            vec![b' '; MAX_REQUEST_BYTES],
            b"\n".to_vec(),
            vec![b'x'; MAX_REQUEST_BYTES + 1],
            b"\n{\"command\":\"snapshot\"}\n".to_vec(),
        ]
        .concat(),
    ));
    assert!(
        matches!(read_frame(&mut input).unwrap(), Some(Frame::Bytes(bytes)) if bytes.len() == MAX_REQUEST_BYTES)
    );
    assert!(matches!(
        read_frame(&mut input).unwrap(),
        Some(Frame::TooLarge)
    ));
    assert!(
        matches!(read_frame(&mut input).unwrap(), Some(Frame::Bytes(bytes)) if bytes == b"{\"command\":\"snapshot\"}")
    );
    assert_eq!(
        MAX_REQUEST_BYTES as u64,
        echo_desktop_bridge::headless_editor::capabilities()["max_request_bytes"]
            .as_u64()
            .unwrap()
    );
}
