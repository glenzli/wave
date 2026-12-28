//! Unadmitted dialogue review material that follows an explicit project save.
//! The ordinary timeline preflight and the acceptance transaction still own
//! revision checks and admission of Originals.
use super::{
    Plan, Request, Result, Target, WaveDialogueCandidates, catalog, error, root_for, target,
};
use crate::audio_edit::{Artifact, WaveAudioEditCandidate, denoise_transition};
use crate::timeline_plan::DialogueRange;
use echo_domain::ContentHash;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File},
    io::{ErrorKind, Read, Write},
    path::{Path, PathBuf},
};
use uuid::Uuid;

const SCHEMA: &str = "wave.dialogue-review/1";
const MAX_MANIFEST: u64 = 1024 * 1024;
const MAX_AUDIO: u64 = 60 * 48_000 * 8 + 65_536;

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct State {
    checked: Vec<DialogueRange>,
    focus: Option<DialogueRange>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cue: Option<DialogueRange>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    proposal_revision_id: Option<i64>,
    batch: bool,
    selection: Value,
    impact: Option<Value>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct SavedDenoise {
    output: ContentHash,
    output_sha256: String,
    frames: u32,
    runtime: echo_core::RuntimeProvenance,
    edge_transition: Option<denoise_transition::Evidence>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Review {
    schema: String,
    project_id: echo_domain::SoundAssemblyId,
    revision_id: i64,
    state: State,
    takes: BTreeMap<String, SavedDenoise>,
}

fn review_dir(root: &Path, id: &str, create: bool) -> Result<Option<PathBuf>> {
    let mut path = root.to_path_buf();
    let id = Uuid::parse_str(id).map_err(error)?.to_string();
    for component in ["cache", "wave-dialogue-reviews", &id] {
        path.push(component);
        if create {
            match fs::create_dir(&path) {
                Ok(()) => {}
                Err(err) if err.kind() == ErrorKind::AlreadyExists => {}
                Err(err) => return Err(error(err)),
            }
        }
        match fs::symlink_metadata(&path) {
            Ok(entry) if entry.is_dir() => {}
            Err(err) if err.kind() == ErrorKind::NotFound && !create => return Ok(None),
            _ => return Err(error("pending review directory is invalid")),
        }
    }
    Ok(Some(path))
}

fn read_bounded(path: &Path, limit: u64) -> Result<Vec<u8>> {
    let metadata = fs::symlink_metadata(path).map_err(error)?;
    if !metadata.is_file() || metadata.len() > limit {
        return Err(error("pending review resource is invalid"));
    }
    let mut bytes = Vec::new();
    File::open(path)
        .map_err(error)?
        .take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(error)?;
    if bytes.len() as u64 > limit {
        return Err(error("pending review resource is too large"));
    }
    Ok(bytes)
}

fn publish(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut file = tempfile::Builder::new()
        .suffix(".part")
        .tempfile_in(
            path.parent()
                .ok_or_else(|| error("missing review directory"))?,
        )
        .map_err(error)?;
    file.write_all(bytes).map_err(error)?;
    file.as_file().sync_all().map_err(error)?;
    file.persist(path).map_err(error)?;
    Ok(())
}

fn read_review(directory: &Path) -> Option<Review> {
    let review: Review =
        serde_json::from_slice(&read_bounded(&directory.join("review.json"), MAX_MANIFEST).ok()?)
            .ok()?;
    (review.schema == SCHEMA && review.takes.len() <= 24 && review.state.checked.len() <= 24)
        .then_some(review)
}

fn take_key(
    plan: &Plan,
    request: &Request,
    source: ContentHash,
    input_sha256: &str,
) -> Result<String> {
    let identity = serde_json::to_vec(&(plan, request, source, input_sha256)).map_err(error)?;
    Ok(blake3::hash(&identity).to_hex().to_string())
}

fn resource_name(hash: ContentHash) -> String {
    format!("{hash}.wav")
}

impl WaveDialogueCandidates {
    pub(crate) fn wave_dialogue_keep(
        &self,
        catalog_path: &str,
        id: &str,
        state: &str,
    ) -> std::result::Result<(), String> {
        self.keep(catalog_path, id, state)
            .map_err(|err| err.message)
    }

    fn keep(&self, catalog_path: &str, id: &str, state: &str) -> Result<()> {
        if state.len() as u64 > MAX_MANIFEST {
            return Err(error("pending review is too large"));
        }
        let state: State = serde_json::from_str(state).map_err(error)?;
        let ranges = self
            .0
            .iter()
            .map(|candidate| {
                let target = target(&candidate.request)?;
                Ok(DialogueRange {
                    clip_id: target.clip_id.to_string(),
                    start_ms: candidate.plan.start_ms,
                    end_ms: candidate.plan.end_ms,
                })
            })
            .collect::<Result<BTreeSet<_>>>()?;
        let checked: BTreeSet<_> = state.checked.iter().collect();
        if checked.len() != state.checked.len()
            || checked.iter().any(|range| !ranges.contains(*range))
            || state
                .focus
                .as_ref()
                .is_some_and(|range| !ranges.contains(range))
            || state
                .cue
                .as_ref()
                .is_some_and(|range| !state.batch || !checked.contains(range))
        {
            return Err(error("checked repairs no longer match their candidates"));
        }
        let first = self
            .0
            .first()
            .ok_or_else(|| error("no prepared dialogue"))?;
        let head = target(&first.request)?;
        if state
            .proposal_revision_id
            .is_some_and(|revision| revision <= 0 || revision > head.revision_id)
        {
            return Err(error("invalid dialogue proposal revision"));
        }
        let catalog = catalog(catalog_path)?;
        catalog.with_transaction(|tx| super::target_revision(tx, head))?;
        let root = root_for(&catalog)?;
        let directory =
            review_dir(&root, id, true)?.ok_or_else(|| error("missing review directory"))?;
        let mut takes = BTreeMap::new();
        let mut retained = BTreeSet::new();
        for candidate in &self.0 {
            let Some(audio) = &candidate.denoised else {
                continue;
            };
            let artifact = audio
                .artifacts
                .first()
                .ok_or_else(|| error("missing dialogue audio"))?;
            let bytes = read_bounded(&artifact.path, MAX_AUDIO)?;
            let output: ContentHash = artifact.blake3.parse().map_err(error)?;
            if blake3::hash(&bytes).to_hex().as_str() != artifact.blake3
                || denoise_transition::sha256(&bytes) != artifact.sha256
            {
                return Err(error("candidate audio changed; generate again"));
            }
            let name = resource_name(output);
            if retained.insert(name.clone()) {
                publish(&directory.join(&name), &bytes)?;
            }
            let key = take_key(
                &candidate.plan,
                &candidate.request,
                audio.source_hash,
                &audio.input_sha256,
            )?;
            takes.insert(
                key,
                SavedDenoise {
                    output,
                    output_sha256: artifact.sha256.clone(),
                    frames: audio.frames,
                    runtime: audio.runtime.clone(),
                    edge_transition: artifact.edge_transition.clone(),
                },
            );
        }
        let review = Review {
            schema: SCHEMA.into(),
            project_id: head.project_id,
            revision_id: head.revision_id,
            state,
            takes,
        };
        let data = serde_json::to_vec(&review).map_err(error)?;
        if data.len() as u64 > MAX_MANIFEST {
            return Err(error("pending review is too large"));
        }
        publish(&directory.join("review.json"), &data)?;
        for entry in fs::read_dir(&directory).map_err(error)?.flatten() {
            let name = entry.file_name();
            if let Some(name) = name.to_str()
                && !retained.contains(name)
                && name
                    .strip_suffix(".wav")
                    .is_some_and(|hash| hash.parse::<ContentHash>().is_ok())
            {
                let _ = fs::remove_file(entry.path());
            }
        }
        Ok(())
    }
}

pub(crate) fn audio_edit_dialogue_review_state(
    catalog_path: &str,
    id: &str,
) -> std::result::Result<String, String> {
    (|| -> Result<String> {
        let root = root_for(&catalog(catalog_path)?)?;
        let saved = review_dir(&root, id, false)?.and_then(|path| read_review(&path));
        let value = saved.map_or_else(|| json!({}), |review| {
            json!({"project_id":review.project_id, "revision_id":review.revision_id, "state":review.state})
        });
        serde_json::to_string(&value).map_err(error)
    })().map_err(|err| err.message)
}

pub(crate) fn audio_edit_dialogue_forget(
    catalog_path: &str,
    id: &str,
) -> std::result::Result<(), String> {
    (|| -> Result<()> {
        let root = root_for(&catalog(catalog_path)?)?;
        if let Some(directory) = review_dir(&root, id, false)? {
            fs::remove_dir_all(directory).map_err(error)?;
        }
        Ok(())
    })()
    .map_err(|err| err.message)
}

pub(super) fn resume(
    catalog_path: &str,
    id: &str,
    plan: &Plan,
    request: &Request,
    source_hash: ContentHash,
    directory: &Path,
    rendered: &Path,
) -> Result<Option<Box<WaveAudioEditCandidate>>> {
    let catalog = catalog(catalog_path)?;
    let root = root_for(&catalog)?;
    let head = target(request)?;
    let Some(saved) = review_dir(&root, id, false)? else {
        return Ok(None);
    };
    let Some(review) = read_review(&saved) else {
        return Ok(None);
    };
    if review.project_id != head.project_id || review.takes.is_empty() {
        return Ok(None);
    }
    let input_sha256 = denoise_transition::sha256(&read_bounded(rendered, MAX_AUDIO)?);
    // Match the exact earlier audio input. The reconstructed candidate below
    // keeps the live revision so the normal acceptance transaction can fence it.
    let saved_request = Request {
        target: Some(Target {
            revision_id: review.revision_id,
            ..head
        }),
        ..request.clone()
    };
    let key = take_key(plan, &saved_request, source_hash, &input_sha256)?;
    let Some(take) = review.takes.get(&key) else {
        return Ok(None);
    };
    let (_, actual) = catalog.with_transaction(|tx| super::source_identity(tx, &root, request))?;
    if source_hash != actual || u64::from(take.frames) != request.duration()? * 48 {
        return Ok(None);
    }
    let bytes = read_bounded(&saved.join(resource_name(take.output)), MAX_AUDIO)?;
    if blake3::hash(&bytes).to_hex().as_str() != take.output.to_string()
        || denoise_transition::sha256(&bytes) != take.output_sha256
    {
        return Ok(None);
    }
    let wav = hound::WavReader::new(std::io::Cursor::new(&bytes)).map_err(error)?;
    let spec = wav.spec();
    if spec.sample_rate != 48_000
        || spec.channels != 2
        || spec.bits_per_sample != 32
        || spec.sample_format != hound::SampleFormat::Float
        || wav.duration() != take.frames
    {
        return Ok(None);
    }
    let directory = directory.canonicalize().map_err(error)?;
    let path = directory.join("enhanced.wav");
    publish(&path, &bytes)?;
    Ok(Some(Box::new(WaveAudioEditCandidate {
        request: request.clone(),
        source_hash,
        input_sha256,
        frames: take.frames,
        runtime: take.runtime.clone(),
        artifacts: vec![Artifact {
            role: "enhanced".into(),
            path,
            sha256: take.output_sha256.clone(),
            blake3: take.output.to_string(),
            edge_transition: take.edge_transition.clone(),
        }],
        directory,
        audition_path: rendered.to_path_buf(),
        job_id: take.runtime.job.id.clone(),
    })))
}

#[cfg(test)]
mod tests;
