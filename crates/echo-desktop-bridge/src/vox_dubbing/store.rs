//! Private task files. The Catalog receipt is the local edit authority;
//! a task-level lock and one-way fence also protect re-opened project copies.
use super::protocol::{self, Candidate, Request};
use serde::Serialize;
use std::{
    fs::{self, File, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
};
use uuid::Uuid;

pub(super) fn private_dir(path: &Path) -> Result<(), String> {
    if !path.is_absolute() {
        return Err("Vox task directory must be absolute".into());
    }
    if let Ok(metadata) = fs::symlink_metadata(path) {
        return if metadata.file_type().is_dir() {
            Ok(())
        } else {
            Err("Vox task directory is not a regular directory".into())
        };
    }
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder.create(path).map_err(|e| e.to_string())?;
    if !fs::symlink_metadata(path)
        .map_err(|e| e.to_string())?
        .file_type()
        .is_dir()
    {
        return Err("invalid Vox task directory".into());
    }
    Ok(())
}

pub(super) fn exists(path: &Path) -> Result<bool, String> {
    match fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e.to_string()),
    }
}

fn exclusive_file(path: &Path) -> std::io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path)
}

// Publish complete bytes without replacing any predecessor. A hard link from
// the unique staging inode is an atomic no-clobber publication on supported
// local project/task volumes.
pub(super) fn publish(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let parent = path.parent().ok_or("missing task file parent")?;
    let staging = parent.join(format!(".wave-{}.part", Uuid::new_v4()));
    let mut file = exclusive_file(&staging).map_err(|e| e.to_string())?;
    let result = (|| -> std::io::Result<()> {
        file.write_all(bytes)?;
        file.sync_all()?;
        fs::hard_link(&staging, path)?;
        #[cfg(unix)]
        File::open(parent)?.sync_all()?;
        Ok(())
    })();
    drop(file);
    let _ = fs::remove_file(&staging);
    result.map_err(|e| e.to_string())
}

pub(super) fn publish_json(path: &Path, value: &impl Serialize) -> Result<(), String> {
    publish(path, &serde_json::to_vec(value).map_err(|e| e.to_string())?)
}

pub(super) fn task_dir(home: &Path, id: Uuid) -> PathBuf {
    home.join(id.to_string())
}
pub(super) fn create_task(home: &Path, request: &Request, bytes: &[u8]) -> Result<PathBuf, String> {
    private_dir(home)?;
    let directory = task_dir(home, request.request_id);
    // A request ID is never reused; don't adopt a pre-existing directory.
    if exists(&directory)? {
        return Err("Vox task identity already exists".into());
    }
    private_dir(&directory)?;
    let path = directory.join("request.json");
    publish(&path, bytes)?;
    Ok(path)
}
pub(super) fn check_request_file(home: &Path, id: Uuid, raw: &[u8]) -> Result<PathBuf, String> {
    let directory = task_dir(home, id);
    if !fs::symlink_metadata(&directory)
        .map_err(|_| "Vox task folder is unavailable")?
        .file_type()
        .is_dir()
    {
        return Err("Vox task folder is unavailable".into());
    }
    let request = directory.join("request.json");
    if protocol::read_bounded(&request, protocol::MAX_REQUEST_BYTES)? != raw {
        return Err("Vox request bytes changed; create a new request".into());
    }
    Ok(directory)
}

pub(super) fn lock(directory: &Path) -> Result<File, String> {
    private_dir(directory)?;
    let path = directory.join(".wave-adoption.lock");
    if exists(&path)?
        && !fs::symlink_metadata(&path)
            .map_err(|e| e.to_string())?
            .file_type()
            .is_file()
    {
        return Err("invalid Wave task lock".into());
    }
    let mut options = OpenOptions::new();
    options.read(true).write(true).create(true).truncate(false);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let guard = options.open(path).map_err(|e| e.to_string())?;
    guard
        .try_lock()
        .map_err(|_| "Vox task is already being adopted or cancelled")?;
    Ok(guard)
}

pub(super) fn fence(directory: &Path) -> PathBuf {
    directory.join(".wave-adoption.json")
}

pub(super) fn ensure_unconsumed(directory: &Path) -> Result<(), String> {
    if exists(&directory.join("cancelled.json"))? {
        return Err("Vox request was cancelled".into());
    }
    if exists(&fence(directory))? || exists(&directory.join("applied.json"))? {
        return Err(
            "Vox result was already adopted or adoption needs recovery; create a new request"
                .into(),
        );
    }
    Ok(())
}

// The preview must use the very bytes reviewed, independently of changes in
// the publisher's folder. The caller owns the disposable preview directory.
pub(super) fn preserve_preview(directory: &Path, candidate: &Candidate) -> Result<PathBuf, String> {
    private_dir(directory)?;
    let path = directory.join(format!("{}.wav", candidate.manifest.audio_blake3));
    if exists(&path)? {
        if protocol::digest(&protocol::read_bounded(
            &path,
            candidate.manifest.audio_bytes,
        )?) != candidate.manifest.audio_blake3
        {
            return Err("review audio copy changed".into());
        }
    } else {
        publish(&path, &candidate.audio)?;
    }
    Ok(path)
}

#[cfg(test)]
mod tests;
