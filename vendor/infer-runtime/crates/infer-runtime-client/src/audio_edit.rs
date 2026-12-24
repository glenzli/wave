//! Bounded local audio transformation. A result is a reviewable set of
//! sample-aligned WAV candidates linked to the exact uploaded source and Job.

use std::{collections::BTreeMap, io::Cursor, path::Path};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use reqwest::multipart::{Form, Part};
use serde::Deserialize;
use sha2::{Digest, Sha256};

use crate::{
    CONSUMER_CORE, Client, Error, JobSnapshot, Result,
    transport::{
        MAX_AUDIO_INPUT_BYTES, MAX_AUDIO_RESPONSE_BYTES, ensure_success, read_bounded,
        read_bounded_file,
    },
};

pub const AUDIO_EDIT_CAPABILITIES: &[&str] = &["infer.audio.editing@20261224.1"];
pub const AUDIO_EDIT_MAX_SECONDS: u32 = 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioEditKind {
    Denoise,
    Restore,
    SeparateVocals,
}

impl AudioEditKind {
    pub const fn intent(self) -> &'static str {
        match self {
            Self::Denoise => "audio.denoise",
            Self::Restore => "audio.restore",
            Self::SeparateVocals => "audio.separate_vocals",
        }
    }

    pub const fn roles(self) -> &'static [&'static str] {
        match self {
            Self::Denoise | Self::Restore => &["enhanced"],
            Self::SeparateVocals => &["vocals", "accompaniment"],
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AudioEditGeometry {
    pub sample_rate_hz: u32,
    pub channels: u16,
    pub frames: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AudioEditSource {
    pub sha256: String,
    pub geometry: AudioEditGeometry,
}

#[derive(Debug, Clone)]
pub struct AudioEditArtifact {
    pub role: String,
    pub sha256: String,
    /// Float32 WAV; exact source rate, channels and number of sample frames.
    pub wav: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct AudioEditResponse {
    pub source: AudioEditSource,
    pub artifacts: Vec<AudioEditArtifact>,
    pub job: JobSnapshot,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireEditArtifact {
    role: String,
    content_type: String,
    byte_length: usize,
    sha256: String,
    wav_base64: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireEditResponse {
    id: String,
    object: String,
    model: String,
    provider: String,
    deployment: String,
    model_build: String,
    physical_model: String,
    placement: String,
    source: AudioEditSource,
    artifacts: Vec<WireEditArtifact>,
}

impl Client {
    /// Runs one offline edit on a WAV selection of at most 60 seconds. It
    /// validates the returned WAVs, source hash and successful local Job.
    pub async fn edit_audio_file(
        &self,
        path: &Path,
        kind: AudioEditKind,
        metadata: &BTreeMap<String, String>,
    ) -> Result<AudioEditResponse> {
        let bytes = read_bounded_file(path, MAX_AUDIO_INPUT_BYTES, "audio selection").await?;
        let geometry = wav_geometry(&bytes, false)
            .ok_or_else(|| Error::Input("audio editing requires nonempty mono/stereo 8–48 kHz PCM/float WAV of at most 60 seconds".into()))?;
        let source = AudioEditSource {
            geometry,
            sha256: format!("{:x}", Sha256::digest(&bytes)),
        };
        let metadata =
            serde_json::to_string(metadata).map_err(|error| Error::Input(error.to_string()))?;
        let response = self
            .send_capability_with(AUDIO_EDIT_CAPABILITIES, move |http, endpoint| {
                let file = Part::bytes(bytes.clone())
                    .file_name("selection.wav")
                    .mime_str("audio/wav")
                    .expect("static mime type");
                http.post(format!("{endpoint}/v1/audio/edits")).multipart(
                    Form::new()
                        .text("model", kind.intent())
                        .text("metadata", metadata.clone())
                        .part("file", file),
                )
            })
            .await?;
        let response = ensure_success(response).await?;
        let wire: WireEditResponse =
            serde_json::from_slice(&read_bounded(response, MAX_AUDIO_RESPONSE_BYTES).await?)
                .map_err(|error| Error::MalformedResponse(error.to_string()))?;
        if wire.id.is_empty()
            || wire.object != "audio.edit"
            || wire.model != kind.intent()
            || wire.placement != "local"
            || wire.source != source
            || wire.artifacts.len() != kind.roles().len()
        {
            return Err(invalid());
        }
        let mut artifacts = Vec::with_capacity(wire.artifacts.len());
        for (artifact, role) in wire.artifacts.into_iter().zip(kind.roles()) {
            if artifact.role != *role
                || artifact.content_type != "audio/wav"
                || artifact.byte_length > MAX_AUDIO_INPUT_BYTES as usize
                || artifact.wav_base64.len() != artifact.byte_length.div_ceil(3) * 4
            {
                return Err(invalid());
            }
            let wav = STANDARD
                .decode(artifact.wav_base64)
                .map_err(|_| invalid())?;
            if wav.len() != artifact.byte_length
                || format!("{:x}", Sha256::digest(&wav)) != artifact.sha256
                || wav_geometry(&wav, true) != Some(source.geometry)
            {
                return Err(invalid());
            }
            artifacts.push(AudioEditArtifact {
                role: artifact.role,
                sha256: artifact.sha256,
                wav,
            });
        }
        let job = self.job(&wire.id).await?;
        if job.id != wire.id
            || job.intent != wire.model
            || job.state != "succeeded"
            || job.provider != wire.provider
            || job.deployment != wire.deployment
            || job.model_build != wire.model_build
            || job.physical_model != wire.physical_model
            || job.placement != "local"
            || job.consumer_core_contract != CONSUMER_CORE
            || job.capability_contract.as_deref() != Some(AUDIO_EDIT_CAPABILITIES[0])
            || job.constraints["placement"] != "local_only"
            || job.constraints["offline_required"] != true
            || job.constraints["fallback"] != "none"
            || job.constraints["max_cost_usd"].as_f64() != Some(0.0)
            || job.attempts.len() != 1
            || job.attempts[0].trigger != "initial"
            || job.attempts[0].outcome != "succeeded"
        {
            return Err(invalid());
        }
        Ok(AudioEditResponse {
            source,
            artifacts,
            job,
        })
    }
}

fn wav_geometry(bytes: &[u8], require_float: bool) -> Option<AudioEditGeometry> {
    let mut reader = hound::WavReader::new(Cursor::new(bytes)).ok()?;
    let spec = reader.spec();
    let geometry = AudioEditGeometry {
        sample_rate_hz: spec.sample_rate,
        channels: spec.channels,
        frames: reader.duration(),
    };
    if bytes.len() > MAX_AUDIO_INPUT_BYTES as usize
        || !(1..=2).contains(&geometry.channels)
        || !(8000..=48000).contains(&geometry.sample_rate_hz)
        || geometry.frames == 0
        || geometry.frames > geometry.sample_rate_hz * AUDIO_EDIT_MAX_SECONDS
        || reader.len() != geometry.frames * u32::from(geometry.channels)
    {
        return None;
    }
    let expected = reader.len() as usize;
    let valid = match spec.sample_format {
        hound::SampleFormat::Float if spec.bits_per_sample == 32 => {
            reader
                .samples::<f32>()
                .take(expected)
                .try_fold(0, |count, sample| {
                    sample
                        .ok()
                        .filter(|value| value.is_finite())
                        .map(|_| count + 1)
                        .ok_or(())
                })
                == Ok(expected)
        }
        hound::SampleFormat::Int
            if !require_float && matches!(spec.bits_per_sample, 16 | 24 | 32) =>
        {
            reader
                .samples::<i32>()
                .take(expected)
                .try_fold(0, |count, sample| sample.map(|_| count + 1))
                .is_ok_and(|count| count == expected)
        }
        _ => false,
    };
    valid.then_some(geometry)
}

fn invalid() -> Error {
    Error::MalformedResponse(
        "audio editing result or Job provenance does not match the input selection".into(),
    )
}
