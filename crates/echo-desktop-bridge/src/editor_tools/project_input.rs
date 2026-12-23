//! Fixed saved-project intake for a new tool session. The host's root lock
//! covers bootstrap; GUI working stores and mutable project paths are never attached.
use crate::{editor_project, session::LibrarySession};
use std::{
    fs,
    io::{Read, Write},
    path::Path,
};

pub(crate) fn open(
    root: &Path,
    project: &Path,
    expected_hash: &str,
    new_id: &str,
) -> Result<Box<LibrarySession>, String> {
    let expected =
        blake3::Hash::from_hex(expected_hash).map_err(|_| "invalid project content hash")?;
    if uuid::Uuid::parse_str(new_id).is_err() {
        return Err("invalid new tool session identity".into());
    }
    // Refuse an existing workspace before making any owned staging directory.
    for entry in fs::read_dir(root).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        if (entry.file_name() != "session.lock" && entry.file_name() != ".editor-host.lock")
            || !entry.file_type().map_err(|e| e.to_string())?.is_file()
        {
            return Err("project intake requires a fresh locked tool directory".into());
        }
    }
    // A saved GUI project uses atomic replacement. Copy through one handle so
    // a concurrent Save cannot mix its previous resources with its new Catalog.
    // In-place SQLite writers are unsupported, including their recovery sidecars.
    for suffix in ["-journal", "-wal", "-shm"] {
        let mut sidecar = project.as_os_str().to_os_string();
        sidecar.push(suffix);
        match Path::new(&sidecar).symlink_metadata() {
            Ok(_) => {
                return Err(
                    "[project_recovery_required] saved project has journal/WAL/SHM sidecars".into(),
                );
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.to_string()),
        }
    }
    let staging = root.join(format!(".project-input-{}", uuid::Uuid::new_v4()));
    fs::create_dir(&staging).map_err(|e| e.to_string())?;
    let result = (|| {
        let fixed = staging.join("input.echo");
        let mut input = fs::File::open(project).map_err(|e| e.to_string())?;
        if !input.metadata().map_err(|e| e.to_string())?.is_file() {
            return Err("saved project must be a regular file".into());
        }
        let mut output = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&fixed)
            .map_err(|e| e.to_string())?;
        let mut buffer = vec![0; 1024 * 1024];
        let mut hash = blake3::Hasher::new();
        loop {
            let count = input.read(&mut buffer).map_err(|e| e.to_string())?;
            if count == 0 {
                break;
            }
            output
                .write_all(&buffer[..count])
                .map_err(|e| e.to_string())?;
            hash.update(&buffer[..count]);
        }
        output.sync_all().map_err(|e| e.to_string())?;
        drop(output);
        if hash.finalize() != expected {
            return Err(
                "[project_hash_conflict] saved project differs from the selected version".into(),
            );
        }
        #[cfg(test)]
        tests::after_copy(project);
        // Check current schema and quiescent storage on the fixed private bytes
        // before the existing project owner opens or extracts anything.
        drop(
            echo_catalog::open_catalog_read_only(&fixed)
                .map_err(|e| format!("[project_recovery_required] {e}"))?,
        );
        let unpacked = staging.join("unpacked");
        editor_project::open(&fixed, &unpacked)?;
        // Initialization rejects every inherited tool key, not just session_id.
        // Validate graph + Original bytes before exposing a resumable Catalog.
        drop(super::open_with_input(
            &unpacked,
            new_id,
            Some(&expected.to_hex().to_string()),
        )?);
        let mut entries = fs::read_dir(&unpacked)
            .map_err(|e| e.to_string())?
            .collect::<std::io::Result<Vec<_>>>()
            .map_err(|e| e.to_string())?;
        entries.sort_by_key(|entry| entry.file_name() == "catalog.sqlite");
        for entry in entries {
            let target = root.join(entry.file_name());
            if target.symlink_metadata().is_ok() {
                return Err("tool intake destination is occupied".into());
            }
            fs::rename(entry.path(), target).map_err(|e| e.to_string())?;
        }
        super::open(root, "")
    })();
    // Only this freshly created staging tree is ours to remove. A process crash
    // can leave an incomplete private root, never a replaced GUI project.
    let _ = fs::remove_dir_all(staging);
    result
}

#[cfg(test)]
mod tests;
