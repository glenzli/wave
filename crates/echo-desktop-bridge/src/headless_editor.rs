//! Exclusive, GUI-independent editor host. The private session and tool owners
//! retain all Catalog, revision, source verification and publication semantics.
use crate::{editor_session, editor_tools, session::LibrarySession};
use serde_json::{Value, json};
use std::{
    fs::{self, File, OpenOptions},
    path::{Path, PathBuf},
};

/// Explicit admission into an independent saved-state editing session.
#[derive(Debug)]
pub enum SessionInput {
    Audio {
        source: PathBuf,
    },
    Project {
        path: PathBuf,
        content_hash_blake3: String,
    },
    Resume,
}
/// A fresh root must not exist. Resume requires an existing tool-owned root.
#[derive(Debug)]
pub struct OpenRequest {
    pub session_root: PathBuf,
    pub input: SessionInput,
}
/// Stable startup error envelope; no credential or runtime configuration data.
#[derive(Debug, thiserror::Error)]
#[error("{message}")]
pub struct EditorError {
    pub code: &'static str,
    pub message: String,
}
impl EditorError {
    pub fn to_json(&self) -> Value {
        json!({"schema_version":1,"ok":false,"error":{"code":self.code,"message":self.message}})
    }
}
fn startup_error(message: String) -> EditorError {
    let code = [
        "session_locked",
        "session_recovery_required",
        "project_hash_conflict",
        "project_recovery_required",
        "unsupported_project_scope",
    ]
    .into_iter()
    .find(|code| message.contains(&format!("[{code}]")))
    .unwrap_or("startup_failed");
    EditorError { code, message }
}

/// One ordered host, retaining the process lock for its entire lifetime.
#[derive(Debug)]
pub struct EditingSession {
    session: Box<LibrarySession>,
}
impl EditingSession {
    /// Opens a saved tool session or admits one local file into a new session.
    /// Does not change cwd, start workers, discover Infer or read preferences.
    /// # Errors
    /// Rejects relative paths, occupied roots, incompatible storage or source changes.
    pub fn open(request: OpenRequest) -> Result<Self, EditorError> {
        let result = (|| {
            let root = request.session_root;
            if !root.is_absolute() {
                return Err("session root must be absolute".into());
            }
            let session = match request.input {
                SessionInput::Resume => {
                    // Never create a lock inside an ordinary GUI/Library store.
                    let root = root.canonicalize().map_err(|e| e.to_string())?;
                    editor_tools::preflight(&root, "", None)?;
                    let guard = lock(&root)?;
                    // Older Qt binaries only hold QLockFile. Never steal that
                    // lock or guess whether its recorded PID is still alive.
                    if root.join("session.lock").symlink_metadata().is_ok() {
                        return Err("[session_locked] Qt session.lock exists; close its host before resuming".into());
                    }
                    retain(editor_tools::open(&root, "")?, guard)
                }
                SessionInput::Audio { source } => {
                    local_file(&source)?;
                    fs::create_dir(&root).map_err(|e| format!("fresh session root: {e}"))?;
                    let root = root.canonicalize().map_err(|e| e.to_string())?;
                    create_audio(&root, &source, &uuid::Uuid::new_v4().to_string())?
                }
                SessionInput::Project {
                    path,
                    content_hash_blake3,
                } => {
                    local_file(&path)?;
                    blake3::Hash::from_hex(&content_hash_blake3)
                        .map_err(|_| "invalid project content hash")?;
                    fs::create_dir(&root).map_err(|e| format!("fresh session root: {e}"))?;
                    let root = root.canonicalize().map_err(|e| e.to_string())?;
                    open_project(
                        &root,
                        &path,
                        &content_hash_blake3,
                        &uuid::Uuid::new_v4().to_string(),
                    )?
                }
            };
            Ok(Self { session })
        })();
        result.map_err(startup_error)
    }
    /// Executes exactly one strict versioned request. Rendering is synchronous
    /// with a cooperative deadline; receipt replay never re-renders media.
    pub fn request(&self, input: &str) -> String {
        editor_tools::headless::request(&self.session, input)
    }
}
/// Static host capabilities; discovery creates no session and probes no runtime.
pub fn capabilities() -> Value {
    editor_tools::headless::capabilities()
}

fn local_file(path: &Path) -> Result<(), String> {
    if !path.is_absolute() || !path.is_file() {
        return Err("input must be an absolute regular local file".into());
    }
    Ok(())
}
fn lock(root: &Path) -> Result<File, String> {
    let path = root.join(".editor-host.lock");
    match path.symlink_metadata() {
        Ok(metadata) if !metadata.is_file() => {
            return Err("[session_locked] host lock is not a regular file".into());
        }
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.to_string()),
        _ => {}
    }
    // This inode persists across process lifetimes. Unlinking it would let two
    // hosts acquire locks on different files with the same pathname.
    let guard = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)
        .map_err(|e| e.to_string())?;
    guard.try_lock().map_err(|e| {
        format!("[session_locked] tool session already owned or lock unavailable: {e}")
    })?;
    Ok(guard)
}
fn retain(mut session: Box<LibrarySession>, guard: File) -> Box<LibrarySession> {
    session.editor_host_lock = Some(guard);
    session
}
pub(crate) fn open_saved(root: &Path, new_id: &str) -> Result<Box<LibrarySession>, String> {
    editor_tools::preflight(root, new_id, None)?;
    let guard = lock(root)?;
    Ok(retain(editor_tools::open(root, new_id)?, guard))
}
pub(crate) fn create_audio(
    root: &Path,
    input: &Path,
    new_id: &str,
) -> Result<Box<LibrarySession>, String> {
    local_file(input)?;
    uuid::Uuid::parse_str(new_id).map_err(|_| "invalid new tool session identity")?;
    let guard = lock(root)?;
    for entry in fs::read_dir(root).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        if (entry.file_name() != "session.lock" && entry.file_name() != ".editor-host.lock")
            || !entry.file_type().map_err(|e| e.to_string())?.is_file()
        {
            return Err("audio intake requires a fresh locked tool directory".into());
        }
    }
    editor_session::import(root, input)?;
    Ok(retain(editor_tools::open(root, new_id)?, guard))
}
pub(crate) fn open_project(
    root: &Path,
    project: &Path,
    project_hash: &str,
    new_id: &str,
) -> Result<Box<LibrarySession>, String> {
    local_file(project)?;
    let guard = lock(root)?;
    Ok(retain(
        editor_tools::project_input::open(root, project, project_hash, new_id)?,
        guard,
    ))
}

#[cfg(test)]
mod tests;
