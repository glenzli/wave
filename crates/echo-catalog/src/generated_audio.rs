//! Immutable Runtime generation receipts. Unlike source declarations, these
//! cannot be cleared by correcting a user label and are not analysis evidence.
use crate::{CatalogError, source_disclosure::error};
use echo_domain::AssetId;
use rusqlite::{Transaction, params};

pub(crate) const SCHEMA_SQL: &str = r"
CREATE TABLE IF NOT EXISTS generated_audio_receipts (
 id INTEGER PRIMARY KEY AUTOINCREMENT,
 asset_id TEXT NOT NULL REFERENCES assets(id),
 runtime_job_id TEXT NOT NULL UNIQUE,
 receipt_json TEXT NOT NULL CHECK(json_valid(receipt_json))
);
CREATE INDEX IF NOT EXISTS generated_audio_asset ON generated_audio_receipts(asset_id,id DESC);
";

/// Preserve execution evidence in the same transaction that admits the source.
/// # Errors
/// Rejects receipts detached from the registered audio or conflicting Job ids.
pub fn record_generated_audio(
    tx: &Transaction<'_>,
    id: AssetId,
    receipt: &serde_json::Value,
) -> Result<(), CatalogError> {
    let (hash, duration): (String, i64) = tx.query_row(
        "SELECT content_hash,duration_millis FROM assets WHERE id=?1",
        [id.to_string()],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let job = &receipt["runtime"]["job"];
    let job_id = job["id"]
        .as_str()
        .filter(|v| !v.is_empty())
        .ok_or_else(|| error("missing generation Job"))?;
    let narration = receipt["schema_version"] == 1 && job["intent"] == "speech.synthesize";
    let request = &receipt["request"];
    // Missing choice is the original schema-2 Small-SFX receipt, never music.
    let choice = request
        .get("model_choice")
        .and_then(serde_json::Value::as_str);
    let music = choice == Some("stable_audio_3_small_music");
    let max_seconds = if choice == Some("stable_audio_open_small") {
        11
    } else {
        30
    };
    let sound_material = matches!(receipt["schema_version"].as_u64(), Some(2 | 3))
        && ((receipt["schema_version"] == 2 && request.get("model_choice").is_none())
            || matches!(
                choice,
                Some(
                    "stable_audio_3_small_sfx"
                        | "stable_audio_3_small_music"
                        | "stable_audio_open_small"
                )
            ))
        && receipt["generation_kind"] == if music { "music" } else { "sound_effect" }
        && job["intent"] == "audio.generate_sound"
        && request["model"] == "audio.generate_sound"
        && prompt_matches(receipt)
        && request["prompt"].as_str().is_some_and(|v| {
            !v.trim().is_empty()
                && v.len() <= 2000
                && (receipt["schema_version"] == 3 || v.chars().count() <= 500)
                && !v.chars().any(char::is_control)
        })
        && request["duration_seconds"]
            .as_i64()
            .is_some_and(|v| (1..=max_seconds).contains(&v) && duration.abs_diff(v * 1000) <= 100)
        && request["seed"]
            .as_u64()
            .is_some_and(|v| u32::try_from(v).is_ok())
        && if music {
            receipt["material_category"] == "music"
        } else {
            matches!(
                receipt["material_category"].as_str(),
                Some("ambience" | "effects")
            )
        };
    if !(narration || sound_material || valid_subscription(receipt, duration))
        || receipt["output_hash"].as_str() != Some(hash.as_str())
        || receipt["duration_millis"].as_i64() != Some(duration)
        || duration <= 0
        || !matches!(job["app_id"].as_str(), Some("echo" | "wave"))
        || job["state"] != "succeeded"
        || job["physical_model"].as_str().is_none_or(str::is_empty)
        || job["model_build"].as_str().is_none_or(str::is_empty)
    {
        return Err(error("invalid generation receipt"));
    }
    let json = serde_json::to_string(receipt).map_err(|e| error(e.to_string()))?;
    tx.execute("INSERT INTO generated_audio_receipts(asset_id,runtime_job_id,receipt_json) VALUES(?1,?2,?3) ON CONFLICT(runtime_job_id) DO NOTHING", params![id.to_string(),job_id,json])?;
    let existing: (String, String) = tx.query_row(
        "SELECT asset_id,receipt_json FROM generated_audio_receipts WHERE runtime_job_id=?1",
        [job_id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    if existing != (id.to_string(), json) {
        return Err(error("generation Job already belongs to another result"));
    }
    Ok(())
}

fn valid_subscription(receipt: &serde_json::Value, duration: i64) -> bool {
    let request = &receipt["request"];
    let job = &receipt["runtime"]["job"];
    let artifacts = &receipt["subscription"];
    let bounded_hash = |value: &serde_json::Value| {
        value.as_str().is_some_and(|s| {
            s.len() == 64
                && s.bytes()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        })
    };
    let deployment = "openai_sound_subscription";
    let intent = job["intent"].as_str().unwrap_or_default();
    let category = receipt["material_category"].as_str();
    let choice = request["model_choice"].as_str();
    let text = receipt["input_text"].as_str().unwrap_or_default();
    let matched_kind = match intent {
        "audio.generate_sound_subscription" => match choice {
            Some("openai_sound_subscription") => {
                receipt["generation_kind"] == "sound_effect"
                    && matches!(category, Some("ambience" | "effects"))
                    && request["prompt"] == text
            }
            Some("openai_sound_subscription_music") => {
                receipt["generation_kind"] == "music"
                    && category == Some("music")
                    && request["prompt"].as_str().is_some_and(|p| {
                        p.strip_suffix(" Instrumental music only. No vocals, singing or speech.")
                            == Some(text)
                    })
            }
            _ => false,
        },
        "speech.synthesize_subscription" => {
            choice == Some(deployment)
                && receipt["generation_kind"].is_null()
                && category.is_none()
                && request["input"] == text
                && request["voice_id"].as_str().is_some_and(|voice| {
                    voice.starts_with("voice_")
                        && (7..=256).contains(&voice.len())
                        && voice
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
                })
        }
        _ => false,
    };
    receipt["schema_version"] == 4
        && matched_kind
        && !text.trim().is_empty()
        && text.chars().count() <= 500
        && request["model"] == intent
        && request["seed"]
            .as_u64()
            .is_some_and(|seed| seed < (1_u64 << 53))
        && request["duration_seconds"].as_f64().is_some_and(|seconds| {
            seconds > 0.0 && seconds <= 120.0 && (seconds * 1000.0).round() as i64 == duration
        })
        && job["app_id"] == "wave"
        && job["capability_contract"] == "infer.audio.sound-subscription@20261224.1"
        && job["deployment"] == deployment
        && job["placement"] == "cloud"
        && job["constraints"]["placement"] == "cloud_only"
        && job["constraints"]["offline_required"] == false
        && job["constraints"]["provider_access_class"] == "subscription"
        && job["constraints"]["fallback"] == "none"
        && job["constraints"]["max_cost_usd"].as_f64() == Some(0.0)
        && job["attempts"].as_array().is_some_and(|a| {
            a.len() == 1
                && a[0]["trigger"] == "initial"
                && a[0]["outcome"] == "succeeded"
                && a[0]["deployment"] == deployment
        })
        && artifacts["sample_rate_hz"] == 48_000
        && artifacts["channels"] == 2
        && artifacts["frames"].as_i64() == duration.checked_mul(48)
        && artifacts["continuation_bytes"]
            .as_u64()
            .is_some_and(|n| (1..=10 * 1024 * 1024).contains(&n))
        && bounded_hash(&artifacts["wav_sha256"])
        && bounded_hash(&artifacts["continuation_sha256"])
        && bounded_hash(&artifacts["continuation_hash"])
}

fn prompt_matches(receipt: &serde_json::Value) -> bool {
    let request = &receipt["request"];
    let preparation = &receipt["prompt_preparation"];
    if receipt["schema_version"] == 3 {
        preparation["original_prompt"] == receipt["input_text"]
            && preparation["effective_prompt"] == request["prompt"]
            && matches!(
                preparation["rules_revision"].as_str(),
                Some(
                    "infer.sound-prompt-preparation@20260926.1"
                        | "infer.sound-prompt-preparation@20260926.2"
                )
            )
            && preparation["preparation_elapsed_ms"]
                .as_u64()
                .is_some_and(|v| v <= 600_000)
            && receipt["input_text"].as_str().is_some_and(|v| {
                !v.trim().is_empty() && v.chars().count() <= 500 && !v.chars().any(char::is_control)
            })
            && if preparation["text_job"].is_null() {
                preparation["effective_prompt"] == preparation["original_prompt"]
            } else {
                let text_job = &preparation["text_job"];
                text_job["app_id"] == receipt["runtime"]["job"]["app_id"]
                    && text_job["intent"] == "text.edit"
                    && text_job["state"] == "succeeded"
                    && text_job["placement"] == "local"
                    && text_job["id"].as_str().is_some_and(|v| !v.is_empty())
                    && text_job["model_build"]
                        .as_str()
                        .is_some_and(|v| !v.is_empty())
                    && text_job["physical_model"]
                        .as_str()
                        .is_some_and(|v| !v.is_empty())
                    && text_job["constraints"]["offline_required"] == true
                    && text_job["constraints"]["fallback"] == "none"
                    && text_job["constraints"]["max_cost_usd"].as_f64() == Some(0.0)
            }
    } else {
        request["prompt"] == receipt["input_text"]
    }
}

#[cfg(test)]
mod tests;
