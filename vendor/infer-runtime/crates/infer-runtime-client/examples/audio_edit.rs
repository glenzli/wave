//! Local audio editing smoke and candidate export using a Consumer-owned credential.

use std::{collections::BTreeMap, fs, path::PathBuf};

use infer_runtime_client::{AudioEditKind, Client};
use serde_json::json;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if args.len() != 5 {
        return Err("usage: audio_edit CREDENTIAL_FILE APP_ID denoise|restore|vocals INPUT.wav NEW_OUTPUT_DIRECTORY".into());
    }
    let expected_app = args[1].to_str().ok_or("APP_ID must be UTF-8")?;
    let kind = match args[2].to_str() {
        Some("denoise") => AudioEditKind::Denoise,
        Some("restore") => AudioEditKind::Restore,
        Some("vocals") => AudioEditKind::SeparateVocals,
        _ => return Err("unknown audio edit operation".into()),
    };
    let input = PathBuf::from(&args[3]);
    let output = PathBuf::from(&args[4]);
    if !output.is_absolute() || output.exists() {
        return Err("provide a new absolute output directory".into());
    }
    let metadata = BTreeMap::from([
        ("infer.policy".into(), "local-first".into()),
        ("infer.priority".into(), "background".into()),
        ("infer.placement".into(), "local_only".into()),
        ("infer.prefer".into(), "local".into()),
        ("infer.offline_required".into(), "true".into()),
        ("infer.capability_floor".into(), "foundational".into()),
        ("infer.latency".into(), "throughput".into()),
        ("infer.fallback".into(), "none".into()),
        ("infer.max_cost_usd".into(), "0".into()),
    ]);
    let client = Client::builder()
        .credential_file(PathBuf::from(&args[0]))
        .build()?;
    let response = client.edit_audio_file(&input, kind, &metadata).await?;
    if response.job.app_id != expected_app {
        return Err("Job belongs to an unexpected Consumer".into());
    }
    fs::create_dir(&output)?;
    let mut artifacts = Vec::new();
    for artifact in response.artifacts {
        let filename = format!("{}.wav", artifact.role);
        fs::write(output.join(&filename), &artifact.wav)?;
        artifacts.push(json!({"role": artifact.role, "filename": filename, "sha256": artifact.sha256, "bytes": artifact.wav.len()}));
    }
    let geometry = response.source.geometry;
    let receipt = json!({
        "source_sha256": response.source.sha256,
        "sample_rate_hz": geometry.sample_rate_hz,
        "channels": geometry.channels,
        "frames": geometry.frames,
        "artifacts": artifacts,
        "job": response.job,
    });
    fs::write(
        output.join("receipt.json"),
        serde_json::to_vec_pretty(&receipt)?,
    )?;
    println!("{}", output.join("receipt.json").display());
    Ok(())
}
