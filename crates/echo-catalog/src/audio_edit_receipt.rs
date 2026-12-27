//! Durable source evidence for local sample-aligned model processing.
use crate::{CatalogError, source_disclosure::error};
use echo_domain::{AssetId, ContentHash, SourceDisclosureKind, SourceDisclosureSpan};
use rusqlite::{OptionalExtension, Transaction, params};
use serde_json::Value;

pub(crate) const KEY_PREFIX: &str = "wave.audio_edit.v1/source/";

pub(crate) fn read_receipt(tx: &Transaction<'_>, id: &str) -> Result<Option<Value>, CatalogError> {
    let key = format!("{KEY_PREFIX}{id}");
    let row: Option<String> = tx
        .query_row("SELECT value FROM catalog_meta WHERE key=?1", [key], |r| {
            r.get(0)
        })
        .optional()?;
    row.as_deref()
        .map(serde_json::from_str)
        .transpose()
        .map_err(|e| error(e.to_string()))
}

pub(crate) fn spans(
    receipt: &Value,
    duration: u64,
) -> Result<Vec<SourceDisclosureSpan>, CatalogError> {
    let kinds: Vec<SourceDisclosureKind> =
        serde_json::from_value(receipt["disclosure_kinds"].clone())
            .map_err(|e| error(e.to_string()))?;
    if !kinds.contains(&SourceDisclosureKind::AiProcessed) || kinds.len() > 3 || duration == 0 {
        return Err(error("invalid audio edit source disclosure"));
    }
    Ok(kinds
        .into_iter()
        .map(|kind| SourceDisclosureSpan {
            kind,
            start_millis: 0,
            end_millis: duration,
            note: String::new(),
        })
        .collect())
}

fn hash(value: &Value) -> bool {
    value.as_str().is_some_and(|value| {
        value.len() == 64
            && value
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    })
}

/// Attaches immutable, verified processing provenance to the accepted asset.
/// If identical bytes were already admitted by the same operation the source
/// identity is reused, without rewriting an existing Original's information.
/// # Errors
/// Rejects an invalid receipt or a receipt detached from the registered source.
pub fn record_audio_edit_receipt(
    tx: &Transaction<'_>,
    id: AssetId,
    receipt: &Value,
) -> Result<(), CatalogError> {
    let (content, duration): (String, i64) = tx.query_row(
        "SELECT content_hash,duration_millis FROM assets WHERE id=?1",
        [id.to_string()],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let source_id = receipt["source_asset_id"]
        .as_str()
        .ok_or_else(|| error("missing audio edit source"))?;
    let original: String = tx.query_row(
        "SELECT content_hash FROM assets WHERE id=?1",
        [source_id],
        |r| r.get(0),
    )?;
    let job = &receipt["runtime"]["job"];
    let role = receipt["role"].as_str().unwrap_or("");
    let kind = receipt["kind"].as_str().unwrap_or("");
    let intent = match kind {
        "denoise" => "audio.denoise",
        "restore" => "audio.restore",
        "separate_vocals" => "audio.separate_vocals",
        _ => return Err(error("audio edit kind is invalid")),
    };
    let range = receipt["range"]
        .as_object()
        .ok_or_else(|| error("missing audio edit range"))?;
    let start = range
        .get("start_ms")
        .and_then(Value::as_u64)
        .ok_or_else(|| error("invalid audio edit range"))?;
    let end = range
        .get("end_ms")
        .and_then(Value::as_u64)
        .ok_or_else(|| error("invalid audio edit range"))?;
    let geometry = &receipt["geometry"];
    let edge = &receipt["edge_transition"];
    if receipt["schema"] != "wave.audio-edit-source/1"
        || receipt["output_blake3"] != content
        || content.parse::<ContentHash>().is_err()
        || receipt["source_blake3"] != original
        || !hash(&receipt["input_sha256"])
        || !hash(&receipt["output_sha256"])
        || end.checked_sub(start).is_none_or(|length| {
            length == 0 || length > 60_000 || i64::try_from(length).ok() != Some(duration)
        })
        || geometry["sample_rate_hz"] != 48000
        || geometry["channels"] != 2
        || geometry["frames"].as_u64() != Some((end - start) * 48)
        || (!edge.is_null()
            && (kind != "denoise"
                || !receipt["target"].is_object()
                || !hash(&edge["model_output_sha256"])
                || edge["frames_per_edge"].as_u64().is_none_or(|frames| {
                    frames == 0 || frames > 720 || frames * 2 >= (end - start) * 48
                })))
        || job["app_id"] != "wave"
        || job["intent"] != intent
        || job["state"] != "succeeded"
        || job["placement"] != "local"
        || job["id"].as_str().is_none_or(str::is_empty)
        || job["capability_contract"] != "infer.audio.editing@20261224.1"
        || job["constraints"]["placement"] != "local_only"
        || job["constraints"]["offline_required"] != true
        || job["constraints"]["fallback"] != "none"
        || job["constraints"]["max_cost_usd"].as_f64() != Some(0.0)
        || if kind == "separate_vocals" {
            !matches!(role, "vocals" | "accompaniment")
        } else {
            role != "enhanced"
        }
    {
        return Err(error(
            "audio edit receipt does not match its immutable source",
        ));
    }
    spans(
        receipt,
        u64::try_from(duration).map_err(|_| error("invalid audio edit duration"))?,
    )?;
    let key = format!("{KEY_PREFIX}{id}");
    tx.execute(
        "INSERT INTO catalog_meta(key,value) VALUES(?1,?2) ON CONFLICT(key) DO NOTHING",
        params![key, receipt.to_string()],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests;
