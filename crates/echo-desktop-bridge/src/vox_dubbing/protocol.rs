//! Versioned file-only Vox contract and strict bounded PCM16 admission.
use echo_domain::{
    AssemblyClipId, AssemblyTrackId, DubbingMode, DubbingPlacement, SoundAssemblyId,
};
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File},
    io::Read,
    path::{Path, PathBuf},
};
use uuid::Uuid;

pub(super) const REQUEST_SCHEMA: &str = "echo.vox-dubbing-request/1";
pub(super) const RESULT_SCHEMA: &str = "vox.echo-dubbing-result/1";
pub(super) const CANCEL_SCHEMA: &str = "echo.vox-dubbing-cancelled/1";
pub(super) const MAX_REQUEST_BYTES: u64 = 256 * 1024;
pub(super) const MAX_RESULT_BYTES: u64 = 512 * 1024;
const MAX_AUDIO_BYTES: u64 = 128 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Target {
    pub project_id: SoundAssemblyId,
    pub revision: String,
    pub track_id: AssemblyTrackId,
    pub clip_id: Option<AssemblyClipId>,
    pub start_ms: u64,
    pub end_ms: u64,
}
impl Target {
    pub fn placement(&self) -> DubbingPlacement {
        DubbingPlacement {
            track_id: self.track_id,
            clip_id: self.clip_id,
            start_ms: self.start_ms,
            end_ms: self.end_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Request {
    pub schema: String,
    pub request_id: Uuid,
    pub mode: DubbingMode,
    pub target: Target,
    pub project_title: Option<String>,
    pub text: Option<String>,
    pub context: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ResultManifest {
    pub schema: String,
    pub request_id: Uuid,
    pub request_blake3: Option<String>,
    pub audio_file: String,
    pub audio_blake3: String,
    pub audio_bytes: u64,
    pub sample_rate_hz: u32,
    pub channels: u16,
    pub frames: u64,
    pub duration_ms: u64,
    pub vox_project_id: String,
    pub source_revision: String,
    pub take_id: String,
    pub take_kind: TakeKind,
    pub text: String,
    pub origin: String,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum TakeKind {
    Segment,
    Recording,
}

#[derive(Debug)]
pub(super) struct Candidate {
    pub manifest: ResultManifest,
    pub manifest_hash: String,
    pub audio: Vec<u8>,
}

fn valid_digest(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
}
pub(super) fn valid_text(value: &str, max: usize) -> bool {
    value.len() <= max && !value.contains('\0')
}
fn valid_identity(value: &str) -> bool {
    !value.trim().is_empty() && value.len() <= 256 && !value.chars().any(char::is_control)
}

pub(super) fn digest(bytes: &[u8]) -> String {
    blake3::hash(bytes).to_hex().to_string()
}

pub(super) fn read_bounded(path: &Path, max: u64) -> Result<Vec<u8>, String> {
    let metadata = fs::symlink_metadata(path).map_err(|e| e.to_string())?;
    if !metadata.file_type().is_file() || metadata.len() > max {
        return Err("invalid or oversized Vox file".into());
    }
    let input = File::open(path).map_err(|e| e.to_string())?;
    if !input.metadata().map_err(|e| e.to_string())?.is_file() {
        return Err("Vox file is not a regular file".into());
    }
    let mut bytes = Vec::new();
    input
        .take(max + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() as u64 != metadata.len() {
        return Err("Vox file changed while reading".into());
    }
    Ok(bytes)
}

pub(super) fn result_path(input: &Path) -> Result<PathBuf, String> {
    if !input.is_absolute() || input.file_name().and_then(|v| v.to_str()) != Some("result.json") {
        return Err("choose an absolute Vox result.json file".into());
    }
    if !fs::symlink_metadata(input)
        .map_err(|e| e.to_string())?
        .file_type()
        .is_file()
    {
        return Err("Vox result is not a regular file".into());
    }
    let parent = input
        .parent()
        .ok_or("missing Vox result directory")?
        .canonicalize()
        .map_err(|e| e.to_string())?;
    Ok(parent.join("result.json"))
}

pub(super) fn load_candidate(path: &Path) -> Result<Candidate, String> {
    let path = result_path(path)?;
    let raw = read_bounded(&path, MAX_RESULT_BYTES)?;
    let manifest: ResultManifest =
        serde_json::from_slice(&raw).map_err(|_| "invalid Vox result manifest")?;
    if manifest.schema != RESULT_SCHEMA
        || manifest.audio_file != "voice.wav"
        || manifest.origin != "ai_generated"
        || !valid_digest(&manifest.audio_blake3)
        || manifest
            .request_blake3
            .as_ref()
            .is_some_and(|hash| !valid_digest(hash))
        || ![
            &manifest.vox_project_id,
            &manifest.source_revision,
            &manifest.take_id,
        ]
        .iter()
        .all(|value| valid_identity(value))
        || !valid_text(&manifest.text, 256 * 1024)
        || manifest.audio_bytes > MAX_AUDIO_BYTES
    {
        return Err("Vox result uses an invalid or unsupported contract".into());
    }
    let audio = read_bounded(&path.with_file_name("voice.wav"), MAX_AUDIO_BYTES)?;
    if audio.len() as u64 != manifest.audio_bytes || digest(&audio) != manifest.audio_blake3 {
        return Err("Vox audio hash or byte size does not match".into());
    }
    let (rate, channels, frames) = inspect_pcm16(&audio)?;
    let duration = ((frames * 1000 + u64::from(rate) / 2) / u64::from(rate)).max(1);
    if rate != manifest.sample_rate_hz
        || channels != manifest.channels
        || frames != manifest.frames
        || duration != manifest.duration_ms
    {
        return Err("Vox audio frame metadata does not match the WAV".into());
    }
    Ok(Candidate {
        manifest,
        manifest_hash: digest(&raw),
        audio,
    })
}

impl Candidate {
    pub fn validate_request(&self, request: &Request, request_hash: &str) -> Result<(), String> {
        if self.manifest.request_id != request.request_id
            || self.manifest.request_blake3.as_deref() != Some(request_hash)
        {
            return Err("Vox returned a different dubbing request".into());
        }
        self.validate_budget(request.mode, request.target.start_ms, request.target.end_ms)
    }
    pub fn validate_budget(
        &self,
        mode: DubbingMode,
        start_ms: u64,
        end_ms: u64,
    ) -> Result<(), String> {
        if mode == DubbingMode::Replace
            && self.manifest.frames * 1000
                > end_ms.saturating_sub(start_ms) * u64::from(self.manifest.sample_rate_hz)
        {
            return Err(
                "Vox voice is longer than the replacement range; shorten or regenerate it".into(),
            );
        }
        Ok(())
    }
}

fn le16(bytes: &[u8]) -> u16 {
    u16::from_le_bytes([bytes[0], bytes[1]])
}
fn le32(bytes: &[u8]) -> u32 {
    u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]])
}

fn chunks(
    mut bytes: &[u8],
    mut visit: impl FnMut(&[u8], &[u8]) -> Result<(), String>,
) -> Result<(), String> {
    let mut count = 0;
    while !bytes.is_empty() {
        if bytes.len() < 8 || count >= 4096 {
            return Err("invalid WAV chunk header".into());
        }
        let length = le32(&bytes[4..8]) as usize;
        let padded = 8_usize
            .checked_add(length)
            .and_then(|n| n.checked_add(length % 2))
            .filter(|n| *n <= bytes.len())
            .ok_or("invalid WAV chunk size")?;
        visit(&bytes[..4], &bytes[8..8 + length])?;
        bytes = &bytes[padded..];
        count += 1;
    }
    Ok(())
}

fn inspect_pcm16(bytes: &[u8]) -> Result<(u32, u16, u64), String> {
    const INVALID: &str = "Vox audio must be a complete mono or stereo PCM16 RIFF WAV";
    if bytes.len() < 44
        || &bytes[..4] != b"RIFF"
        || &bytes[8..12] != b"WAVE"
        || u64::from(le32(&bytes[4..8])) + 8 != bytes.len() as u64
    {
        return Err(INVALID.into());
    }
    let mut format = None;
    let mut data = None;
    let mut generated = false;
    chunks(&bytes[12..], |tag, payload| {
        match tag {
            b"fmt " => {
                if format.is_some() || payload.len() < 16 {
                    return Err(INVALID.into());
                }
                let channels = le16(&payload[2..4]);
                let rate = le32(&payload[4..8]);
                if le16(payload) != 1
                    || !(1..=2).contains(&channels)
                    || !(8000..=384_000).contains(&rate)
                    || le16(&payload[14..16]) != 16
                    || le16(&payload[12..14]) != channels * 2
                    || le32(&payload[8..12]) != rate * u32::from(channels) * 2
                {
                    return Err(INVALID.into());
                }
                format = Some((rate, channels));
            }
            b"data" => {
                if data.replace(payload.len()).is_some() {
                    return Err(INVALID.into());
                }
            }
            b"LIST" if payload.starts_with(b"INFO") => {
                chunks(&payload[4..], |info, value| {
                    if info == b"ICMT" {
                        let comment = std::str::from_utf8(value)
                            .map_err(|_| "invalid WAV source disclosure")?
                            .trim_end_matches('\0');
                        if echo_domain::decode_portable_disclosure(comment).is_some_and(|kinds| {
                            kinds.contains(&echo_domain::SourceDisclosureKind::AiGenerated)
                        }) {
                            generated = true;
                        }
                    }
                    Ok(())
                })?;
            }
            _ => {}
        }
        Ok(())
    })?;
    let (rate, channels) = format.ok_or(INVALID)?;
    let data = data.ok_or(INVALID)?;
    let align = usize::from(channels) * 2;
    if data == 0 || data % align != 0 {
        return Err(INVALID.into());
    }
    if !generated {
        return Err("Vox WAV is missing the AI-generated source disclosure".into());
    }
    Ok((rate, channels, (data / align) as u64))
}
