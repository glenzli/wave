//! Explicit subscription Sound operations with verified native WAV and private
//! matching continuations. Local sound and speech APIs are independent.

use std::{
    collections::{BTreeMap, BTreeSet},
    fmt,
    io::Cursor,
};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};

use crate::{
    CONSUMER_CORE, Client, Error, JobSnapshot, Result,
    transport::{MAX_AUDIO_RESPONSE_BYTES, MAX_JSON_RESPONSE_BYTES, ensure_success, read_bounded},
};

pub const SOUND_SUBSCRIPTION_CAPABILITY: &str = "infer.audio.sound-subscription@20261224.1";
pub const SOUND_SUBSCRIPTION_CAPABILITIES: &[&str] = &[SOUND_SUBSCRIPTION_CAPABILITY];
pub const SOUND_SUBSCRIPTION_DEPLOYMENT: &str = "openai_sound_subscription";
pub const SOUND_SUBSCRIPTION_MODEL: &str = "openai/sound";
pub const SOUND_SUBSCRIPTION_INTENT: &str = "audio.generate_sound_subscription";
pub const SOUND_SUBSCRIPTION_SPEECH_INTENT: &str = "speech.synthesize_subscription";
const BASE: &str = "/v1/audio/sound-subscriptions";
const MAX_WAV: usize = 180 * 48_000 * 4 + 4096;
const MAX_CONTINUATION: usize = 10 * 1024 * 1024;
const MAX_SEED: u64 = (1 << 53) - 1;

#[derive(Debug, Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum SoundSubscriptionKind {
    SoundEffect,
    Ambience,
    Music,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct SoundSubscriptionRequest {
    pub kind: SoundSubscriptionKind,
    pub prompt: String,
    pub duration_seconds: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seed: Option<u64>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub metadata: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct SoundSpeechSegment {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct SoundSubscriptionSpeechRequest {
    pub voice_id: String,
    pub prompt: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub language: Option<String>,
    pub duration_seconds: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seed: Option<u64>,
    pub transcript: Vec<SoundSpeechSegment>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub metadata: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct SoundVoiceProfile {
    pub voice_id: String,
    pub description: String,
}

#[derive(Clone)]
pub struct SoundSubscriptionResponse {
    pub wav: Vec<u8>,
    pub wav_sha256: String,
    /// Matching opaque Sound continuation. Keep with the original WAV in
    /// private project storage. Never display or log this attachment.
    pub continuation: Vec<u8>,
    pub continuation_sha256: String,
    pub sample_rate_hz: u32,
    pub channels: u16,
    pub frames: u32,
    pub duration_seconds: f64,
    pub seed: u64,
    pub voice_id: Option<String>,
    pub job: JobSnapshot,
}

impl fmt::Debug for SoundSubscriptionResponse {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("SoundSubscriptionResponse")
            .field("wav_bytes", &self.wav.len())
            .field("wav_sha256", &self.wav_sha256)
            .field("continuation_bytes", &self.continuation.len())
            .field("continuation_sha256", &self.continuation_sha256)
            .field("frames", &self.frames)
            .field("seed", &self.seed)
            .field("voice_id", &self.voice_id)
            .field("job", &self.job)
            .finish_non_exhaustive()
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireResponse {
    id: String,
    object: String,
    model: String,
    provider: String,
    deployment: String,
    model_build: String,
    physical_model: String,
    placement: String,
    sample_rate_hz: u32,
    channels: u16,
    frames: u32,
    duration_seconds: f64,
    seed: u64,
    voice_id: Option<String>,
    wav_sha256: String,
    wav_base64: String,
    continuation_sha256: String,
    continuation_base64: String,
}

impl Client {
    pub async fn generate_sound_subscription(
        &self,
        request: &SoundSubscriptionRequest,
    ) -> Result<SoundSubscriptionResponse> {
        let frames = validate_common(
            &request.prompt,
            request.duration_seconds,
            180.0,
            request.seed,
        )?;
        let mut request = request.clone();
        request.metadata = fixed_metadata(&request.metadata)?;
        let response = self
            .send_capability_with(SOUND_SUBSCRIPTION_CAPABILITIES, |http, endpoint| {
                http.post(format!("{endpoint}{BASE}")).json(&request)
            })
            .await?;
        self.decode_sound_subscription(
            response,
            SOUND_SUBSCRIPTION_INTENT,
            frames,
            request.seed,
            None,
        )
        .await
    }

    pub async fn synthesize_sound_subscription(
        &self,
        request: &SoundSubscriptionSpeechRequest,
    ) -> Result<SoundSubscriptionResponse> {
        let frames = validate_common(
            &request.prompt,
            request.duration_seconds,
            120.0,
            request.seed,
        )?;
        if !valid_voice_id(&request.voice_id)
            || request.transcript.is_empty()
            || request.transcript.len() > 128
            || request.language.as_ref().is_some_and(|value| {
                value.trim().is_empty() || value.len() > 64 || value.chars().any(char::is_control)
            })
        {
            return Err(input_error());
        }
        let mut end = 0.0;
        let mut total = 0usize;
        for row in &request.transcript {
            total = total.saturating_add(row.text.len());
            if !row.start.is_finite()
                || !row.end.is_finite()
                || row.start < end
                || row.start >= row.end
                || row.end > request.duration_seconds
                || row.text.trim().is_empty()
                || row.text.contains('\0')
                || row.text.len() > 4096
                || total > 16_384
            {
                return Err(input_error());
            }
            end = row.end;
        }
        let mut request = request.clone();
        request.metadata = fixed_metadata(&request.metadata)?;
        let response = self
            .send_capability_with(SOUND_SUBSCRIPTION_CAPABILITIES, |http, endpoint| {
                http.post(format!("{endpoint}{BASE}/speech")).json(&request)
            })
            .await?;
        self.decode_sound_subscription(
            response,
            SOUND_SUBSCRIPTION_SPEECH_INTENT,
            frames,
            request.seed,
            Some(&request.voice_id),
        )
        .await
    }

    /// Complete public VoiceCaster roster, scoped to the App's authorized
    /// Sound speech deployment. Personal saved voices are never listed.
    pub async fn sound_voice_catalog(&self) -> Result<Vec<SoundVoiceProfile>> {
        let response = self
            .send_capability_with(SOUND_SUBSCRIPTION_CAPABILITIES, |http, endpoint| {
                http.get(format!("{endpoint}{BASE}/voices"))
            })
            .await?;
        let result: Vec<SoundVoiceProfile> = serde_json::from_slice(
            &read_bounded(ensure_success(response).await?, MAX_JSON_RESPONSE_BYTES).await?,
        )
        .map_err(|_| malformed())?;
        let mut ids = BTreeSet::new();
        if result.is_empty()
            || result.len() > 2048
            || result.iter().any(|voice| {
                !valid_voice_id(&voice.voice_id)
                    || voice.description.trim().is_empty()
                    || voice.description.len() > 16_384
                    || voice.description.contains('\0')
                    || !ids.insert(&voice.voice_id)
            })
        {
            return Err(malformed());
        }
        Ok(result)
    }

    async fn decode_sound_subscription(
        &self,
        response: reqwest::Response,
        intent: &str,
        frames: u32,
        seed: Option<u64>,
        voice: Option<&str>,
    ) -> Result<SoundSubscriptionResponse> {
        let wire: WireResponse = serde_json::from_slice(
            &read_bounded(ensure_success(response).await?, MAX_AUDIO_RESPONSE_BYTES).await?,
        )
        .map_err(|_| malformed())?;
        if wire.id.is_empty()
            || wire.object != "audio.sound_subscription"
            || wire.model != intent
            || wire.provider.is_empty()
            || wire.deployment != SOUND_SUBSCRIPTION_DEPLOYMENT
            || wire.physical_model != SOUND_SUBSCRIPTION_MODEL
            || wire.model_build.is_empty()
            || wire.placement != "cloud"
            || wire.sample_rate_hz != 48_000
            || wire.channels != 2
            || wire.frames != frames
            || wire.duration_seconds != f64::from(frames) / 48_000.0
            || wire.seed > MAX_SEED
            || seed.is_some_and(|seed| seed != wire.seed)
            || wire.voice_id.as_deref() != voice
        {
            return Err(malformed());
        }
        let wav = decode_artifact(&wire.wav_base64, &wire.wav_sha256, MAX_WAV)?;
        let continuation = decode_artifact(
            &wire.continuation_base64,
            &wire.continuation_sha256,
            MAX_CONTINUATION,
        )?;
        validate_wav(&wav, frames)?;
        let job = self.job(&wire.id).await?;
        if job.id != wire.id
            || job.intent != intent
            || job.state != "succeeded"
            || job.provider != wire.provider
            || job.deployment != wire.deployment
            || job.model_build != wire.model_build
            || job.physical_model != wire.physical_model
            || job.placement != "cloud"
            || job.consumer_core_contract != CONSUMER_CORE
            || job.capability_contract.as_deref() != Some(SOUND_SUBSCRIPTION_CAPABILITY)
            || job.constraints["placement"] != "cloud_only"
            || job.constraints["prefer"] != "cloud"
            || job.constraints["provider_access_class"] != "subscription"
            || job.constraints["offline_required"] != false
            || job.constraints["fallback"] != "none"
            || job.constraints["max_cost_usd"].as_f64() != Some(0.0)
            || job.constraints["named_route"]
                != json!({"kind":"deployment","ordered_ids":[SOUND_SUBSCRIPTION_DEPLOYMENT]})
            || job.attempts.len() != 1
            || job.attempts[0].trigger != "initial"
            || job.attempts[0].outcome != "succeeded"
            || job.attempts[0].provider != wire.provider
            || job.attempts[0].deployment != wire.deployment
        {
            return Err(malformed());
        }
        Ok(SoundSubscriptionResponse {
            wav,
            wav_sha256: wire.wav_sha256,
            continuation,
            continuation_sha256: wire.continuation_sha256,
            sample_rate_hz: wire.sample_rate_hz,
            channels: wire.channels,
            frames: wire.frames,
            duration_seconds: wire.duration_seconds,
            seed: wire.seed,
            voice_id: wire.voice_id,
            job,
        })
    }
}

fn fixed_metadata(metadata: &BTreeMap<String, String>) -> Result<BTreeMap<String, String>> {
    let mut metadata = metadata.clone();
    if metadata.contains_key("infer.model_profile_ids") {
        return Err(input_error());
    }
    for (key, required) in [
        ("infer.provider_access_class", "subscription"),
        ("infer.placement", "cloud_only"),
        ("infer.prefer", "cloud"),
        ("infer.offline_required", "false"),
        ("infer.deployment_ids", SOUND_SUBSCRIPTION_DEPLOYMENT),
        ("infer.fallback", "none"),
        ("infer.max_cost_usd", "0"),
    ] {
        if metadata.get(key).is_some_and(|value| {
            value != required
                && !(key == "infer.max_cost_usd" && value.parse::<f64>().ok() == Some(0.0))
        }) {
            return Err(input_error());
        }
        metadata.insert(key.into(), required.into());
    }
    Ok(metadata)
}

fn validate_common(prompt: &str, seconds: f64, maximum: f64, seed: Option<u64>) -> Result<u32> {
    let tenths = seconds * 10.0;
    if prompt.trim().is_empty()
        || prompt.len() > 4096
        || prompt.chars().any(char::is_control)
        || !seconds.is_finite()
        || !(0.1..=maximum).contains(&seconds)
        || (tenths - tenths.round()).abs() > 1e-7
        || seed.is_some_and(|seed| seed > MAX_SEED)
    {
        return Err(input_error());
    }
    Ok(tenths.round() as u32 * 4800)
}

fn valid_voice_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.'))
}

fn decode_artifact(encoded: &str, digest: &str, maximum: usize) -> Result<Vec<u8>> {
    if encoded.len() > maximum.div_ceil(3) * 4 {
        return Err(malformed());
    }
    let bytes = STANDARD.decode(encoded).map_err(|_| malformed())?;
    if bytes.is_empty()
        || bytes.len() > maximum
        || format!("{:x}", Sha256::digest(&bytes)) != digest
    {
        return Err(malformed());
    }
    Ok(bytes)
}

fn validate_wav(wav: &[u8], frames: u32) -> Result<()> {
    if wav.len() < 44
        || &wav[..4] != b"RIFF"
        || &wav[8..12] != b"WAVE"
        || u32::from_le_bytes(wav[4..8].try_into().unwrap()) as usize != wav.len() - 8
    {
        return Err(malformed());
    }
    let mut reader = hound::WavReader::new(Cursor::new(wav)).map_err(|_| malformed())?;
    let spec = reader.spec();
    if spec.sample_rate != 48_000
        || spec.channels != 2
        || spec.bits_per_sample != 16
        || spec.sample_format != hound::SampleFormat::Int
        || reader.duration() != frames
        || reader.len() != frames * 2
    {
        return Err(malformed());
    }
    if reader
        .samples::<i16>()
        .try_fold(0u32, |count, sample| sample.map(|_| count + 1))
        .ok()
        != Some(frames * 2)
    {
        return Err(malformed());
    }
    Ok(())
}

fn input_error() -> Error {
    Error::Input(
        "invalid bounded Sound subscription request or conflicting routing metadata".into(),
    )
}
fn malformed() -> Error {
    Error::MalformedResponse(
        "Sound result, private continuation or Job provenance is invalid".into(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn subscription_metadata_is_pinned_and_conflicts_fail_before_io() {
        let fixed = fixed_metadata(&BTreeMap::new()).unwrap();
        assert_eq!(fixed["infer.placement"], "cloud_only");
        assert_eq!(fixed["infer.deployment_ids"], SOUND_SUBSCRIPTION_DEPLOYMENT);
        assert_eq!(fixed["infer.prefer"], "cloud");
        assert!(
            fixed_metadata(&BTreeMap::from([(
                "infer.offline_required".into(),
                "true".into()
            )]))
            .is_err()
        );
        assert!(
            fixed_metadata(&BTreeMap::from([(
                "infer.model_profile_ids".into(),
                "other".into()
            )]))
            .is_err()
        );
        assert!(validate_common("original ambience", 2.0, 180.0, Some(MAX_SEED)).is_ok());
        assert!(validate_common("original ambience", 2.05, 180.0, Some(MAX_SEED)).is_err());
    }
}
