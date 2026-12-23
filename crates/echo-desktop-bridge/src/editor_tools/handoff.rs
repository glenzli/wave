//! A saved-state portable copy for human continuation. This owner publishes an
//! independent project, never transfers the live tool root or GUI draft authority.
use super::{
    Base, LibrarySession, Result, SessionError, check_base, failure, no_pending, receipt, root,
    store, stored_snapshot, verified_snapshot,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{fs, path::Path};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct PendingHandoff {
    base: Base,
    request_key: String,
    request_hash: String,
    candidate: String,
    destination: String,
    content_hash_blake3: String,
    size_bytes: u64,
}
fn check_file(path: &Path, pending: &PendingHandoff) -> Result<()> {
    let metadata = fs::symlink_metadata(path).map_err(failure)?;
    if !metadata.is_file()
        || metadata.len() != pending.size_bytes
        || echo_core::hash_file(path).map_err(failure)?.to_string() != pending.content_hash_blake3
    {
        return Err(failure("portable handoff bytes changed"));
    }
    crate::editor_project::verify_saved_project(path).map_err(failure)
}
fn partial(pending: &PendingHandoff, published: bool, error: impl std::fmt::Display) -> Value {
    json!({"schema_version":1,"ok":false,"command":"handoff","status":if published {"published_unrecorded"} else {"prepared_unresolved"},"request_key":pending.request_key,"request_hash":pending.request_hash,"destination":pending.destination,"output_path":if published {Some(&pending.destination)} else {None},"output_hash_blake3":pending.content_hash_blake3,"candidate_path":pending.candidate,"error":{"code":"pending_handoff","message":error.to_string()}})
}
fn publish(session: &LibrarySession, pending: &PendingHandoff) -> Value {
    let candidate = Path::new(&pending.candidate);
    let destination = Path::new(&pending.destination);
    let mut published = super::publication::same_file_identity(candidate, destination);
    let result = (|| -> Result<Value> {
        check_file(candidate, pending)?;
        check_base(&verified_snapshot(session)?.base, &pending.base)?;
        session.validate_export_destination(&pending.destination)?;
        if !published {
            if fs::symlink_metadata(destination).is_ok() {
                return Err(failure(
                    "handoff destination exists without proof of this request's publication; both files preserved",
                ));
            }
            fs::hard_link(candidate, destination).map_err(failure)?;
            published = true;
        }
        check_file(destination, pending)?;
        let response = json!({"schema_version":1,"ok":true,"command":"handoff","status":"published","request_key":pending.request_key,"request_hash":pending.request_hash,"base":pending.base,"output_path":pending.destination,"output_hash_blake3":pending.content_hash_blake3,"size_bytes":pending.size_bytes,"handoff_scope":"independent_saved_project_copy","human_open_arguments":["--project",pending.destination],"tool_identity_in_project":false,"tool_previews_in_project":false});
        session.catalog().with_transaction(|tx| {
            check_base(&stored_snapshot(tx, root(session)?)?.base, &pending.base)?;
            store(tx, &pending.request_key, &pending.request_hash, &response)?;
            echo_catalog::set_editor_tool_pending_handoff(tx, None)?;
            Ok::<_, SessionError>(())
        })?;
        let _ = fs::remove_file(candidate);
        Ok(response)
    })();
    result.unwrap_or_else(|error| partial(pending, published, error.message))
}
pub(super) fn request(
    session: &LibrarySession,
    key: &str,
    hash: &str,
    base: &Base,
    destination: &str,
) -> Result<Value> {
    if let Some(value) = session
        .catalog()
        .with_transaction(|tx| receipt(tx, key, hash))?
    {
        if value.get("status").and_then(Value::as_str) != Some("prepared_handoff") {
            return Ok(value);
        }
        let pending: PendingHandoff = serde_json::from_value(
            value
                .get("pending")
                .cloned()
                .ok_or_else(|| failure("invalid pending handoff receipt"))?,
        )
        .map_err(failure)?;
        if session
            .catalog()
            .with_transaction(echo_catalog::editor_tool_pending_handoff)?
            .as_deref()
            != Some(key)
        {
            return Err(failure("pending handoff pointer mismatch"));
        }
        return Ok(publish(session, &pending));
    }
    check_base(&verified_snapshot(session)?.base, base)?;
    session.catalog().with_transaction(no_pending)?;
    let destination = super::publication::new_destination(session, destination, "echo")?;
    let parent = Path::new(&destination)
        .parent()
        .ok_or_else(|| failure("handoff destination parent unavailable"))?;
    if parent.starts_with(root(session)?) {
        return Err(failure(
            "save the handoff outside the tool working directory",
        ));
    }
    let candidate = parent.join(format!(".echo-handoff-{}.partial", uuid::Uuid::new_v4()));
    let pending = prepare(session, key, hash, base, destination, &candidate)?;
    Ok(publish(session, &pending))
}
fn prepare(
    session: &LibrarySession,
    key: &str,
    hash: &str,
    base: &Base,
    destination: String,
    candidate: &Path,
) -> Result<PendingHandoff> {
    let mut candidate_created = false;
    let prepared = (|| -> Result<PendingHandoff> {
        crate::editor_project::save_handoff_candidate(root(session)?, candidate)
            .map_err(failure)?;
        candidate_created = true;
        check_base(&verified_snapshot(session)?.base, base)?;
        let pending = PendingHandoff {
            base: base.clone(),
            request_key: key.into(),
            request_hash: hash.into(),
            candidate: candidate.to_string_lossy().into_owned(),
            destination,
            content_hash_blake3: echo_core::hash_file(candidate)
                .map_err(failure)?
                .to_string(),
            size_bytes: fs::metadata(candidate).map_err(failure)?.len(),
        };
        check_file(candidate, &pending)?;
        session.catalog().with_transaction(|tx| {
            no_pending(tx)?;
            check_base(&stored_snapshot(tx, root(session)?)?.base, base)?;
            store(
                tx,
                key,
                hash,
                &json!({"status":"prepared_handoff","pending":pending}),
            )?;
            echo_catalog::set_editor_tool_pending_handoff(tx, Some(key))?;
            Ok::<_, SessionError>(())
        })?;
        Ok(pending)
    })();
    if prepared.is_err() && candidate_created {
        let _ = fs::remove_file(candidate);
    }
    prepared
}

#[cfg(test)]
mod tests;
