//! The on-disk contract with Rhythm. Never read a sibling app's project store.
use super::{Result, RhythmCueCancel, error};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeSet,
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
};
use uuid::Uuid;

pub(super) const REQUEST_SCHEMA: &str = "wave.rhythm-cue-request/1";
pub(super) const RESULT_SCHEMA: &str = "rhythm.wave-audio/1";
pub(super) const RATE: u32 = 48_000;
pub(super) const CHANNELS: u16 = 2;
pub(super) const REFERENCE: &str = "reference.wav";
pub(super) const REQUEST: &str = "request.json";
const RESULT_MANIFEST: &str = "rhythm-audio.json";
const MAX_MANIFEST_BYTES: u64 = 128 * 1024;
const MAX_SCORE_BYTES: u64 = 32 * 1024 * 1024;
const MAX_PACKAGE_AUDIO_BYTES: u64 = 8 * 1024 * 1024 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Request {
    pub schema: String,
    pub request_id: Uuid,
    pub title: String,
    pub brief: String,
    pub start_ms: u64,
    pub end_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reference: Option<Reference>,
}

impl Request {
    pub fn frames(&self) -> u64 {
        (self.end_ms - self.start_ms) * 48
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Reference {
    file: String,
    sha256: String,
    sample_rate_hz: u32,
    channels: u16,
    frames: u64,
}

impl Reference {
    pub fn read(directory: &Path, frames: u64) -> Result<Self> {
        let path = directory.join(REFERENCE);
        check_wave(&path, frames)?;
        Ok(Self {
            file: REFERENCE.into(),
            sha256: sha_file(&path, max_wave_bytes(frames))?,
            sample_rate_hz: RATE,
            channels: CHANNELS,
            frames,
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Stem {
    pub id: String,
    pub name: String,
    file: String,
    pub sha256: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Score {
    score_file: String,
    score_sha256: String,
    pub first_bar: u32,
    pub bar_count: u32,
    pub tempo_bpm: f64,
    pub meter_numerator: u16,
    pub meter_denominator: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Manifest {
    schema: String,
    pub request_id: Option<Uuid>,
    pub request_sha256: Option<String>,
    pub title: String,
    sample_rate_hz: u32,
    channels: u16,
    pub frames: u64,
    pub tracks: Vec<Stem>,
    pub source: Score,
}

pub(super) struct Package {
    pub manifest: Manifest,
    pub identity: String,
    folder: PathBuf,
}

impl Package {
    pub fn load(path: &Path) -> Result<Self> {
        if !path.is_absolute()
            || path.file_name().and_then(|name| name.to_str()) != Some(RESULT_MANIFEST)
        {
            return Err(error(
                "choose the rhythm-audio.json file from a Rhythm export",
            ));
        }
        let folder = path
            .parent()
            .ok_or_else(|| error("missing Rhythm package folder"))?;
        require_directory(folder)?;
        let raw = read_small(path, MAX_MANIFEST_BYTES)?;
        let manifest: Manifest = serde_json::from_slice(&raw).map_err(error)?;
        let frames = manifest.frames;
        if manifest.schema != RESULT_SCHEMA
            || manifest.sample_rate_hz != RATE
            || manifest.channels != CHANNELS
            || frames == 0
            || frames % 48 != 0
            || frames / 48 > echo_domain::MAX_ASSEMBLY_DURATION_MILLIS
            || manifest.tracks.is_empty()
            || manifest.tracks.len() > echo_domain::MAX_ASSEMBLY_TRACKS
            || max_wave_bytes(frames) * manifest.tracks.len() as u64 > MAX_PACKAGE_AUDIO_BYTES
            || !valid_text(&manifest.title, 256)
            || manifest.request_id.is_some() != manifest.request_sha256.is_some()
            || manifest
                .request_sha256
                .as_deref()
                .is_some_and(|sha| !valid_sha(sha))
        {
            return Err(error("invalid Rhythm export geometry or identity"));
        }
        let score = &manifest.source;
        if score.score_file != "score.rhythm"
            || !valid_sha(&score.score_sha256)
            || score.bar_count == 0
            || score.first_bar.checked_add(score.bar_count).is_none()
            || !score.tempo_bpm.is_finite()
            || score.tempo_bpm <= 0.0
            || score.meter_numerator == 0
            || !score.meter_denominator.is_power_of_two()
            || sha_file(&folder.join(&score.score_file), MAX_SCORE_BYTES)? != score.score_sha256
        {
            return Err(error("the Rhythm score snapshot is invalid or changed"));
        }
        let mut ids = BTreeSet::new();
        let mut files = BTreeSet::new();
        for stem in &manifest.tracks {
            if !valid_text(&stem.id, 128)
                || !valid_text(&stem.name, echo_domain::MAX_ASSEMBLY_TRACK_NAME_CHARACTERS)
                || !valid_sha(&stem.sha256)
                || !safe_wav_name(&stem.file)
                || !ids.insert(&stem.id)
                || !files.insert(stem.file.to_ascii_lowercase())
            {
                return Err(error("invalid or duplicate Rhythm track"));
            }
        }
        Ok(Self {
            manifest,
            identity: sha(&raw),
            folder: folder.to_owned(),
        })
    }

    pub fn preview(&self, directory: &Path, cancel: &RhythmCueCancel) -> Result<Vec<PathBuf>> {
        require_directory(directory)?;
        self.manifest
            .tracks
            .iter()
            .map(|stem| {
                cancel.check()?;
                let path = audition_path(directory, stem);
                let max = max_wave_bytes(self.manifest.frames);
                if !path.exists() {
                    let source = self.folder.join(&stem.file);
                    let reader = regular_file(&source, max)?;
                    let mut staged = tempfile::NamedTempFile::new_in(directory).map_err(error)?;
                    let hash = copy_sha(reader, &mut staged, max, Some(cancel), None)?;
                    if hash != stem.sha256 {
                        return Err(error("a Rhythm stem changed after export"));
                    }
                    check_wave(staged.path(), self.manifest.frames)?;
                    cancel.check()?;
                    staged.persist_noclobber(&path).map_err(error)?;
                } else if copy_sha(
                    regular_file(&path, max)?,
                    std::io::sink(),
                    max,
                    Some(cancel),
                    None,
                )? != stem.sha256
                {
                    return Err(error("the private Rhythm audition copy has changed"));
                }
                Ok(path)
            })
            .collect()
    }
}

pub(super) fn audition_path(directory: &Path, stem: &Stem) -> PathBuf {
    directory.join(format!("{}.wav", stem.sha256))
}

pub(super) fn latest(directory: &Path) -> Result<PathBuf> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Latest {
        manifest: String,
    }
    require_directory(directory)?;
    let marker: Latest = serde_json::from_slice(&read_small(&directory.join("latest.json"), 4096)?)
        .map_err(error)?;
    let (take, name) = marker
        .manifest
        .split_once('/')
        .ok_or_else(|| error("invalid Rhythm take path"))?;
    if name != RESULT_MANIFEST
        || take
            .strip_prefix("take-")
            .and_then(|id| Uuid::parse_str(id).ok())
            .is_none()
    {
        return Err(error("invalid Rhythm take path"));
    }
    let folder = directory.join(take);
    require_directory(&folder)?;
    Ok(folder.join(name))
}

pub(super) fn latest_identity(directory: &Path) -> Result<Option<String>> {
    match fs::symlink_metadata(directory.join("latest.json")) {
        Ok(_) => sha_file(&latest(directory)?, MAX_MANIFEST_BYTES).map(Some),
        Err(failure) if failure.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(failure) => Err(error(failure)),
    }
}

pub(super) fn max_wave_bytes(frames: u64) -> u64 {
    frames * 4 + 65_536
}

fn check_wave(path: &Path, frames: u64) -> Result<()> {
    let file = regular_file(path, max_wave_bytes(frames))?;
    if file.metadata().map_err(error)?.len() < frames * 4 + 44 {
        return Err(error("the Rhythm WAV file is truncated"));
    }
    let reader = hound::WavReader::new(file).map_err(error)?;
    let spec = reader.spec();
    if spec.sample_rate != RATE
        || spec.channels != CHANNELS
        || spec.bits_per_sample != 16
        || spec.sample_format != hound::SampleFormat::Int
        || u64::from(reader.duration()) != frames
    {
        return Err(error(
            "Rhythm audio must be exact-length 48 kHz stereo PCM16",
        ));
    }
    Ok(())
}

pub(super) fn require_directory(path: &Path) -> Result<()> {
    if !fs::symlink_metadata(path)
        .map_err(error)?
        .file_type()
        .is_dir()
    {
        return Err(error("expected a regular Rhythm task directory"));
    }
    Ok(())
}

pub(super) fn regular_file(path: &Path, max: u64) -> Result<File> {
    let metadata = fs::symlink_metadata(path).map_err(error)?;
    if !metadata.file_type().is_file() || metadata.len() > max {
        return Err(error("invalid Rhythm file or size"));
    }
    let file = File::open(path).map_err(error)?;
    let opened = file.metadata().map_err(error)?;
    if !opened.is_file() || opened.len() > max {
        return Err(error("invalid Rhythm file or size"));
    }
    Ok(file)
}

fn read_small(path: &Path, max: u64) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    regular_file(path, max)?
        .take(max + 1)
        .read_to_end(&mut bytes)
        .map_err(error)?;
    if bytes.len() as u64 > max {
        return Err(error("Rhythm manifest grew while reading"));
    }
    Ok(bytes)
}

pub(super) fn sha_file(path: &Path, max: u64) -> Result<String> {
    copy_sha(regular_file(path, max)?, std::io::sink(), max, None, None)
}

pub(super) fn copy_sha(
    mut reader: impl Read,
    mut writer: impl Write,
    max: u64,
    cancel: Option<&RhythmCueCancel>,
    mut content: Option<&mut blake3::Hasher>,
) -> Result<String> {
    let mut hash = Sha256::new();
    let mut buffer = [0; 65_536];
    let mut total = 0;
    loop {
        if let Some(cancel) = cancel {
            cancel.check()?;
        }
        let count = reader.read(&mut buffer).map_err(error)?;
        if count == 0 {
            break;
        }
        total += count as u64;
        if total > max {
            return Err(error("Rhythm file grew while reading"));
        }
        hash.update(&buffer[..count]);
        if let Some(content) = content.as_deref_mut() {
            content.update(&buffer[..count]);
        }
        writer.write_all(&buffer[..count]).map_err(error)?;
    }
    Ok(format!("{:x}", hash.finalize()))
}

pub(super) fn sha(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

fn valid_sha(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
}

pub(super) fn valid_text(value: &str, max: usize) -> bool {
    !value.trim().is_empty()
        && value.chars().count() <= max
        && !value
            .chars()
            .any(|c| c.is_control() && !matches!(c, '\n' | '\t'))
}

fn safe_wav_name(value: &str) -> bool {
    value.len() <= 100
        && value.ends_with(".wav")
        && !value.starts_with('.')
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}
