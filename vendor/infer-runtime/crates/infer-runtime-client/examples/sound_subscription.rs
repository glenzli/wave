//! Explicit subscription smoke using a Consumer-owned credential. Outputs are
//! original WAV and its private matching continuation, with a payload-free Job.

use std::{collections::BTreeMap, fs, path::PathBuf};

use infer_runtime_client::{
    Client, SoundSpeechSegment, SoundSubscriptionKind, SoundSubscriptionRequest,
    SoundSubscriptionSpeechRequest,
};
use serde_json::json;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() < 3 {
        return Err("usage: sound_subscription CREDENTIAL_FILE APP_ID catalog|sound|speech [NEW_OUTPUT_DIR] [PUBLIC_VOICE_ID]".into());
    }
    let client = Client::builder().credential_file(&args[0]).build()?;
    if args[2] == "catalog" && args.len() == 3 {
        let voices = client.sound_voice_catalog().await?;
        println!("{} public VoiceCaster profiles", voices.len());
        return Ok(());
    }
    let output = PathBuf::from(args.get(3).ok_or("missing output directory")?);
    if !output.is_absolute() || output.exists() {
        return Err("provide a new absolute output directory".into());
    }
    let metadata = BTreeMap::from([
        ("infer.policy".into(), "local-first".into()),
        (
            "infer.priority".into(),
            if args[1] == "wave" {
                "background"
            } else {
                "interactive"
            }
            .into(),
        ),
        ("infer.capability_floor".into(), "foundational".into()),
        ("infer.latency".into(), "balanced".into()),
    ]);
    let result = match args[2].as_str() {
        "sound" if args.len() == 4 => client.generate_sound_subscription(&SoundSubscriptionRequest {
            kind:SoundSubscriptionKind::SoundEffect,
            prompt:"A single small ceramic cup placed gently on a wooden table, with a short natural tap and quiet indoor room tone.".into(),
            duration_seconds:2.0, seed:Some(41_724), metadata,
        }).await?,
        "speech" if args.len() == 5 => client.synthesize_sound_subscription(&SoundSubscriptionSpeechRequest {
            voice_id:args[4].clone(),prompt:"Clear, calm dry narration, close microphone and natural pacing.".into(),
            language:Some("English".into()),duration_seconds:5.0,seed:Some(41_725),
            transcript:vec![SoundSpeechSegment{start:0.3,end:4.7,text:"This is a short audio editing test. Everything is ready.".into()}],metadata,
        }).await?,
        _ => return Err("invalid Sound subscription operation or missing public voice ID".into()),
    };
    if result.job.app_id != args[1] {
        return Err("unexpected Consumer identity".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        fs::DirBuilder::new().mode(0o700).create(&output)?;
    }
    #[cfg(not(unix))]
    fs::create_dir(&output)?;
    fs::write(output.join("original.wav"), &result.wav)?;
    fs::write(output.join("original.dat"), &result.continuation)?;
    fs::write(
        output.join("receipt.json"),
        serde_json::to_vec_pretty(&json!({
            "wav_sha256":result.wav_sha256, "wav_bytes":result.wav.len(),
            "continuation_sha256":result.continuation_sha256,"continuation_bytes":result.continuation.len(),
            "sample_rate_hz":result.sample_rate_hz,"channels":result.channels,"frames":result.frames,
            "duration_seconds":result.duration_seconds,"seed":result.seed,"voice_id":result.voice_id,"job":result.job
        }))?,
    )?;
    println!("{}", output.join("receipt.json").display());
    Ok(())
}
