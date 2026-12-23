//! Evidence from an explicitly accepted Vox result. This is external declared
//! generation provenance, separate from authenticated local Runtime receipts.
use crate::{CatalogError, source_disclosure::error};
use echo_domain::AssetId;
use rusqlite::{OptionalExtension, Transaction, params};
use serde_json::{Value, json};

pub(crate) const SOURCE_KEY_PREFIX: &str = "wave_vox_dubbing_v1/source/";

/// Preserves the first validated handoff for an immutable source. Every
/// subsequent placement retains its exact result in the editor's adoption receipt.
///
/// # Errors
/// Returns an error if the declared result cannot be associated with the asset.
pub fn record_vox_source(
    tx: &Transaction<'_>,
    asset_id: AssetId,
    manifest_hash: &str,
    manifest: &Value,
) -> Result<(), CatalogError> {
    let (hash, duration): (String, i64) = tx.query_row(
        "SELECT content_hash,duration_millis FROM assets WHERE id=?1",
        [asset_id.to_string()],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    if manifest_hash.len() != 64
        || !manifest_hash
            .bytes()
            .all(|v| v.is_ascii_digit() || (b'a'..=b'f').contains(&v))
        || manifest["schema"] != "vox.echo-dubbing-result/1"
        || manifest["origin"] != "ai_generated"
        || manifest["audio_blake3"] != hash
        || manifest["duration_ms"].as_i64() != Some(duration)
        || duration <= 0
    {
        return Err(error("Vox source receipt does not match its Original"));
    }
    let key = format!("{SOURCE_KEY_PREFIX}{asset_id}");
    let value = json!({"manifest_hash":manifest_hash,"manifest":manifest}).to_string();
    tx.execute(
        "INSERT INTO catalog_meta(key,value) VALUES(?1,?2) ON CONFLICT(key) DO NOTHING",
        params![key, value],
    )?;
    Ok(())
}

pub(crate) fn has_vox_source(tx: &Transaction<'_>, id: &str) -> Result<bool, CatalogError> {
    let key = format!("{SOURCE_KEY_PREFIX}{id}");
    let exists: Option<i64> = tx
        .query_row("SELECT 1 FROM catalog_meta WHERE key=?1", [key], |r| {
            r.get(0)
        })
        .optional()?;
    Ok(exists.is_some())
}

#[cfg(test)]
mod tests;
