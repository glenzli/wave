//! Opt-in saved-state diagnostics. Only file metadata is observed, after the
//! Catalog snapshot closes; a lock-file observation is never a lease or liveness claim.
use serde_json::{Value, json};
use std::{
    fs,
    path::{Component, Path, PathBuf},
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedAdjustmentSummary {
    pub trim_start_millis: u64,
    pub trim_end_millis: Option<u64>,
    pub fade_in_millis: u64,
    pub fade_out_millis: u64,
    pub gain_centibels: i16,
    pub edit_segment_count: usize,
}
impl SavedAdjustmentSummary {
    pub(super) fn from_saved(
        duration: Option<u64>,
        saved: Option<&echo_catalog::AssetAdjustmentRevision>,
    ) -> Self {
        saved.map_or(
            Self {
                trim_start_millis: 0,
                trim_end_millis: duration,
                fade_in_millis: 0,
                fade_out_millis: 0,
                gain_centibels: 0,
                edit_segment_count: usize::from(duration.is_some()),
            },
            |saved| {
                let g = &saved.graph;
                Self {
                    trim_start_millis: g.trim_start_millis(),
                    trim_end_millis: Some(g.trim_end_millis()),
                    fade_in_millis: g.fade_in_millis(),
                    fade_out_millis: g.fade_out_millis(),
                    gain_centibels: g.gain_centibels(),
                    edit_segment_count: g.edit_timeline().segments().len(),
                }
            },
        )
    }
    fn to_json(&self) -> Value {
        json!({"projection":"basic_controls_only", "trim_start_ms":self.trim_start_millis,"trim_end_ms":self.trim_end_millis,"fade_in_ms":self.fade_in_millis,"fade_out_ms":self.fade_out_millis,"gain_centibels":self.gain_centibels,"edit_segment_count":self.edit_segment_count})
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SourceStatus {
    PresentUnverified,
    Missing,
    SizeMismatch,
    NotRegularFile,
    OutsideSession,
    Unavailable,
}
impl SourceStatus {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::PresentUnverified => "present_unverified",
            Self::Missing => "missing",
            Self::SizeMismatch => "size_mismatch",
            Self::NotRegularFile => "not_regular_file",
            Self::OutsideSession => "outside_session",
            Self::Unavailable => "unavailable",
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SourceDiagnostic {
    pub asset_id: String,
    pub source_name: String,
    pub status: SourceStatus,
    pub observed_size_bytes: Option<u64>,
    pub saved_adjustment: SavedAdjustmentSummary,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionDiagnostics {
    pub lock_file_observation: String,
    pub sources: Vec<SourceDiagnostic>,
}
impl SessionDiagnostics {
    pub(super) fn to_json(&self) -> Value {
        json!({
            "source_observation":"metadata_only_after_catalog_snapshot",
            "source_bytes_verified":false,"gui_draft_state":"unknown",
            "session_lock_file":self.lock_file_observation,"session_owner_state":"unknown",
            "write_authority":false,"next_action":"review_in_owning_echo_window",
            "sources":self.sources.iter().map(|s| json!({"asset_id":s.asset_id,"source_name":s.source_name,"status":s.status.as_str(),"observed_size_bytes":s.observed_size_bytes,"saved_adjustment":s.saved_adjustment.to_json()})).collect::<Vec<_>>()
        })
    }
}
pub(super) struct SourceInput {
    pub asset_id: String,
    pub path: PathBuf,
    pub expected_size: u64,
    pub adjustment: SavedAdjustmentSummary,
}
pub(super) fn observe(root: &Path, inputs: Vec<SourceInput>) -> SessionDiagnostics {
    let lock_file_observation = match fs::symlink_metadata(root.join("session.lock")) {
        Ok(_) => "present",
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => "not_observed",
        Err(_) => "unavailable",
    }
    .to_owned();
    let canonical_root = root.canonicalize().ok();
    let sources = inputs
        .into_iter()
        .map(|input| {
            let (status, observed_size_bytes) = observe_source(canonical_root.as_deref(), &input);
            SourceDiagnostic {
                asset_id: input.asset_id,
                source_name: input
                    .path
                    .file_name()
                    .unwrap_or_default()
                    .to_string_lossy()
                    .chars()
                    .take(240)
                    .collect(),
                status,
                observed_size_bytes,
                saved_adjustment: input.adjustment,
            }
        })
        .collect();
    SessionDiagnostics {
        lock_file_observation,
        sources,
    }
}
fn observe_source(root: Option<&Path>, input: &SourceInput) -> (SourceStatus, Option<u64>) {
    if input.path.is_absolute()
        || input.path.components().any(|c| {
            matches!(
                c,
                Component::ParentDir | Component::Prefix(_) | Component::RootDir
            )
        })
    {
        return (SourceStatus::OutsideSession, None);
    }
    let Some(root) = root else {
        return (SourceStatus::Unavailable, None);
    };
    let resolved = match root.join(&input.path).canonicalize() {
        Ok(path) => path,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return (SourceStatus::Missing, None),
        Err(_) => return (SourceStatus::Unavailable, None),
    };
    if !resolved.starts_with(root) {
        return (SourceStatus::OutsideSession, None);
    }
    match fs::metadata(resolved) {
        Ok(m) if !m.is_file() => (SourceStatus::NotRegularFile, None),
        Ok(m) => (
            if m.len() == input.expected_size {
                SourceStatus::PresentUnverified
            } else {
                SourceStatus::SizeMismatch
            },
            Some(m.len()),
        ),
        Err(_) => (SourceStatus::Unavailable, None),
    }
}
#[cfg(test)]
mod tests;
