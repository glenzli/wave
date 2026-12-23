//! Durable private-tool request receipts. These bounded, namespaced metadata
//! values travel with Catalog backups; callers own the surrounding transaction.
use crate::{CatalogError, CatalogErrorKind};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};

const IDENTITY_KEY: &str = "editor_tool_v1/session_id";
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EditorToolReceipt {
    pub request_hash: String,
    pub payload_json: String,
}
fn invalid(message: &str) -> CatalogError {
    CatalogError::new(CatalogErrorKind::Constraint, message)
}
fn receipt_key(key: &str) -> Result<String, CatalogError> {
    if key.is_empty()
        || key.len() > 96
        || !key
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-_".contains(&c))
    {
        return Err(invalid(
            "request key must contain 1 to 96 ASCII letters, digits, hyphens or underscores",
        ));
    }
    Ok(format!("editor_tool_v1/request/{key}"))
}
/// Reads the identity of a tool-owned private session.
/// # Errors
/// Returns a Catalog read failure.
pub fn editor_tool_identity(tx: &Transaction<'_>) -> Result<Option<String>, CatalogError> {
    tx.query_row(
        "SELECT value FROM catalog_meta WHERE key=?1",
        [IDENTITY_KEY],
        |r| r.get(0),
    )
    .optional()
    .map_err(Into::into)
}
/// Initializes a tool identity once, refusing adoption by a different session.
/// # Errors
/// Rejects invalid identities or an existing different identity.
pub fn initialize_editor_tool_identity(tx: &Transaction<'_>, id: &str) -> Result<(), CatalogError> {
    if uuid::Uuid::parse_str(id).is_err() {
        return Err(invalid("invalid tool session identity"));
    }
    if let Some(existing) = editor_tool_identity(tx)? {
        return if existing == id {
            Ok(())
        } else {
            Err(invalid("tool session identity mismatch"))
        };
    }
    tx.execute(
        "INSERT INTO catalog_meta(key,value) VALUES(?1,?2)",
        params![IDENTITY_KEY, id],
    )?;
    Ok(())
}
/// Starts a fresh tool identity tied to an exact saved-project input.
/// Old tool metadata is never adopted from a portable project.
/// # Errors
/// Rejects invalid digests, inherited tool metadata and Catalog failures.
pub fn initialize_editor_tool_project(
    tx: &Transaction<'_>,
    id: &str,
    project_hash: &str,
) -> Result<(), CatalogError> {
    if project_hash.len() != 64
        || !project_hash
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
    {
        return Err(invalid("invalid project content hash"));
    }
    let supported: bool = tx.query_row(
        "SELECT (SELECT count(*) FROM assets)=1 AND NOT EXISTS(SELECT 1 FROM sound_assemblies) AND NOT EXISTS(SELECT 1 FROM sound_assembly_revisions)",
        [], |r| r.get(0),
    )?;
    if !supported {
        return Err(invalid(
            "[unsupported_project_scope] tool project requires exactly one source and no assembly history",
        ));
    }
    let inherited: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM catalog_meta WHERE key GLOB 'editor_tool_v1/*')",
        [],
        |r| r.get(0),
    )?;
    if inherited {
        return Err(invalid(
            "[unsupported_project_scope] saved project contains private tool metadata",
        ));
    }
    initialize_editor_tool_identity(tx, id)?;
    tx.execute(
        "INSERT INTO catalog_meta(key,value) VALUES('editor_tool_v1/input_project_hash_blake3',?1)",
        [project_hash],
    )?;
    Ok(())
}
/// Returns the fixed saved-project input, absent for audio-file intake.
/// # Errors
/// Returns a Catalog read failure.
pub fn editor_tool_input_project_hash(
    tx: &Transaction<'_>,
) -> Result<Option<String>, CatalogError> {
    tx.query_row(
        "SELECT value FROM catalog_meta WHERE key='editor_tool_v1/input_project_hash_blake3'",
        [],
        |r| r.get(0),
    )
    .optional()
    .map_err(Into::into)
}

/// Reads an immutable request identity and its latest publication state.
/// # Errors
/// Rejects invalid keys or corrupt persisted receipts.
pub fn editor_tool_receipt(
    tx: &Transaction<'_>,
    key: &str,
) -> Result<Option<EditorToolReceipt>, CatalogError> {
    let value: Option<String> = tx
        .query_row(
            "SELECT value FROM catalog_meta WHERE key=?1",
            [receipt_key(key)?],
            |r| r.get(0),
        )
        .optional()?;
    value
        .map(|v| serde_json::from_str(&v).map_err(|_| invalid("invalid stored tool receipt")))
        .transpose()
}
// A complete 128-region pending render job must remain durably recoverable.
// This bounds the JSON payload, independently of the stdio request envelope.
const MAX_RECEIPT_PAYLOAD_BYTES: usize = 128 * 1024;

/// Stores a bounded receipt without permitting a key to change request identity.
/// The caller must include its mutation in this same transaction.
/// # Errors
/// Rejects invalid payloads, conflicting keys and Catalog write failures.
pub fn store_editor_tool_receipt(
    tx: &Transaction<'_>,
    key: &str,
    receipt: &EditorToolReceipt,
) -> Result<(), CatalogError> {
    if receipt.request_hash.len() != 64
        || !receipt.request_hash.bytes().all(|c| c.is_ascii_hexdigit())
        || receipt.payload_json.len() > MAX_RECEIPT_PAYLOAD_BYTES
        || serde_json::from_str::<serde_json::Value>(&receipt.payload_json).is_err()
    {
        return Err(invalid("invalid tool receipt"));
    }
    if let Some(existing) = editor_tool_receipt(tx, key)? {
        if existing.request_hash != receipt.request_hash {
            return Err(invalid(
                "request key already identifies a different request",
            ));
        }
    }
    let value =
        serde_json::to_string(receipt).map_err(|_| invalid("cannot encode tool receipt"))?;
    tx.execute("INSERT INTO catalog_meta(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value", params![receipt_key(key)?,value])?;
    Ok(())
}

/// Returns the one prepared export which must be resolved before more edits.
/// # Errors
/// Returns a Catalog read failure.
pub fn editor_tool_pending_export(tx: &Transaction<'_>) -> Result<Option<String>, CatalogError> {
    tx.query_row(
        "SELECT value FROM catalog_meta WHERE key='editor_tool_v1/pending_export'",
        [],
        |r| r.get(0),
    )
    .optional()
    .map_err(Into::into)
}
/// Sets or clears the prepared export pointer in the receipt transaction.
/// # Errors
/// Rejects invalid keys and Catalog write failures.
pub fn set_editor_tool_pending_export(
    tx: &Transaction<'_>,
    key: Option<&str>,
) -> Result<(), CatalogError> {
    if let Some(key) = key {
        receipt_key(key)?;
        tx.execute("INSERT INTO catalog_meta(key,value) VALUES('editor_tool_v1/pending_export',?1) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key])?;
    } else {
        tx.execute(
            "DELETE FROM catalog_meta WHERE key='editor_tool_v1/pending_export'",
            [],
        )?;
    }
    Ok(())
}

/// Returns the prepared portable handoff that must be resolved before editing.
/// # Errors
/// Returns a Catalog read failure.
pub fn editor_tool_pending_handoff(tx: &Transaction<'_>) -> Result<Option<String>, CatalogError> {
    tx.query_row(
        "SELECT value FROM catalog_meta WHERE key='editor_tool_v1/pending_handoff'",
        [],
        |r| r.get(0),
    )
    .optional()
    .map_err(Into::into)
}
/// Sets or clears the portable handoff pointer in its receipt transaction.
/// # Errors
/// Rejects invalid keys and Catalog write failures.
pub fn set_editor_tool_pending_handoff(
    tx: &Transaction<'_>,
    key: Option<&str>,
) -> Result<(), CatalogError> {
    if let Some(key) = key {
        receipt_key(key)?;
        tx.execute("INSERT INTO catalog_meta(key,value) VALUES('editor_tool_v1/pending_handoff',?1) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key])?;
    } else {
        tx.execute(
            "DELETE FROM catalog_meta WHERE key='editor_tool_v1/pending_handoff'",
            [],
        )?;
    }
    Ok(())
}
/// Removes private tool identity and receipts from a portable candidate copy.
/// Call only on the copy; the live tool Catalog retains its retry authority.
/// The packaging owner must compact the copy to remove deleted-page remnants.
/// # Errors
/// Returns a Catalog write failure.
pub fn clear_editor_tool_metadata(tx: &Transaction<'_>) -> Result<(), CatalogError> {
    tx.execute(
        "DELETE FROM catalog_meta WHERE key GLOB 'editor_tool_v1/*'",
        [],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests;
