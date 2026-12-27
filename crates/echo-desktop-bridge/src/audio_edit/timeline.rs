//! Prepare the optional media for a revision-pinned plan and admit its mix
//! edits and sources in one Catalog transaction after native review.
use super::{
    Request, Result, Target, WaveAudioEditCandidate, admit_sources, audio_edit_generate, catalog,
    checked, error, now_millis, root_for, source_identity, target_revision,
};
use crate::ffi::SoundAssemblyClipSourceWire;
use crate::session::unadjusted_assembly_source;
use crate::timeline_plan::{Compiled, Plan, Sound};
use echo_core::{
    CoreError, CoreErrorKind, GeneratedAudioCandidate, InferRuntimeConfig, SoundMaterialModel,
    SoundMaterialSpec,
};
use echo_domain::{AssemblyClipId, AssetId, ContentHash, SoundAssembly};
use rusqlite::{Transaction, params};
use serde_json::{Value, json};
use std::{
    fs,
    path::{Path, PathBuf},
};
use uuid::Uuid;

const MAX_AUDITION_MILLIS: u64 = 60_000;

#[derive(Debug)]
pub struct WaveTimelineEditCandidate {
    plan: Plan,
    request: Request,
    source_hash: ContentHash,
    input: PathBuf,
    denoised: Option<Box<WaveAudioEditCandidate>>,
    sound: Option<GeneratedAudioCandidate>,
    sound_path: PathBuf,
    job_id: Uuid,
}

fn pinned_request(request: &str, plan: &Plan, compiled: &Compiled<'_>) -> Result<Request> {
    let mut request: Request = serde_json::from_str(request).map_err(error)?;
    let target = request
        .target
        .ok_or_else(|| error("select one timeline clip"))?;
    if request.kind != "denoise"
        || (target.start_ms, target.end_ms) != (plan.start_ms, plan.end_ms)
        || request.range_duration()? != plan.end_ms - plan.start_ms
    {
        return Err(error("the plan must target the pinned selection"));
    }
    request.start_ms = request
        .start_ms
        .checked_add(compiled.start_ms - plan.start_ms)
        .ok_or_else(|| error("invalid source time"))?;
    request.end_ms = request
        .start_ms
        .checked_add(compiled.end_ms - compiled.start_ms)
        .ok_or_else(|| error("invalid source time"))?;
    request.target = Some(Target {
        start_ms: compiled.start_ms,
        end_ms: compiled.end_ms,
        ..target
    });
    Ok(request)
}

fn target(request: &Request) -> Result<Target> {
    request
        .target
        .ok_or_else(|| error("select one timeline clip"))
}

fn arrange(
    mut document: SoundAssembly,
    target: Target,
    compiled: &Compiled<'_>,
    denoised: Option<AssetId>,
    sound: Option<AssetId>,
    new_track_name: &str,
) -> Result<(SoundAssembly, Vec<AssemblyClipId>)> {
    let mut ids = Vec::new();
    if compiled.edits_selection() {
        let batch = checked(document.edit_clip_selection(
            target.placement(),
            compiled.trim,
            denoised,
            compiled.gain,
        ))?;
        document = batch.document;
        ids = batch.clip_ids;
    }
    if let Some(place) = compiled.placement {
        let (asset, spec) = sound
            .zip(compiled.sound.as_ref())
            .ok_or_else(|| error("generated sound is missing"))?;
        ids.push(checked(document.place_material(
            asset,
            place.start_ms,
            u64::from(spec.duration_seconds) * 1000,
            place.track_id,
            new_track_name,
        ))?);
    }
    Ok((document, ids))
}

pub(crate) fn audio_edit_timeline_preflight(
    catalog_path: &str,
    request: &str,
    plan: &str,
) -> std::result::Result<String, String> {
    (|| -> Result<String> {
        let plan: Plan = serde_json::from_str(plan).map_err(error)?;
        let compiled = plan.compile().map_err(error)?;
        let request = pinned_request(request, &plan, &compiled)?;
        let catalog = catalog(catalog_path)?;
        let root = root_for(&catalog)?;
        let target = target(&request)?;
        let (path, hash, mix_preview) = catalog.with_transaction(|tx| -> Result<_> {
            let (path, hash) = source_identity(tx, &root, &request)?;
            // Check fades, gain and destination capacity before spending a model job.
            let base = target_revision(tx, target)?;
            let (proposed, edited_ids) = arrange(
                base.assembly,
                target,
                &compiled,
                compiled.denoise.then(AssetId::new),
                compiled.sound.as_ref().map(|_| request.asset_id),
                "Sound effects",
            )?;
            let mix_preview =
                if !compiled.trim && compiled.edits_selection() && compiled.sound.is_none() {
                    proposed
                    .tracks()
                    .iter()
                    .find(|track| track.id() == target.track_id)
                    .map(|track| json!({
                        "clips": track.clips(),
                        "replacement_clip_id": edited_ids.first().filter(|_| compiled.denoise),
                    }))
                } else {
                    None
                };
            Ok((path, hash, mix_preview))
        })?;
        let audition_end_ms = request.end_ms.min(request.start_ms + MAX_AUDITION_MILLIS);
        serde_json::to_string(&json!({
            "path": path,
            "source_blake3": hash.to_string(),
            "prepare_audio": compiled.edits_selection(),
            "start_ms": request.start_ms,
            "end_ms": audition_end_ms,
            "mix_preview": mix_preview,
        }))
        .map_err(error)
    })()
    .map_err(|e| e.message)
}

fn generate_sound(
    sound: &Sound<'_>,
    directory: &Path,
    endpoint: &str,
) -> Result<GeneratedAudioCandidate> {
    fs::create_dir(directory).map_err(error)?;
    let spec = SoundMaterialSpec {
        model: SoundMaterialModel::from_choice("openai_sound_subscription").map_err(error)?,
        prompt: sound.prompt.into(),
        duration_seconds: sound.duration_seconds,
        seed: Uuid::new_v4().as_u128() as u32,
        ambience: false,
    };
    let candidate = echo_core::generate_sound_material(
        &spec,
        directory,
        InferRuntimeConfig {
            base_url: endpoint.into(),
            credential_path: echo_core::infer_runtime_credential_path().unwrap_or_default(),
        },
    )
    .map_err(error)?;
    if u64::from(candidate.sound_effect_frames().unwrap_or(0))
        < u64::from(sound.duration_seconds) * 48_000
    {
        return Err(error(
            "Sound returned fewer frames than the requested duration",
        ));
    }
    Ok(candidate)
}

pub(crate) fn audio_edit_timeline_prepare(
    catalog_path: &str,
    request: &str,
    plan: &str,
    rendered: &str,
    directory: &str,
    source_hash: &str,
    endpoint: &str,
    job_id: &str,
) -> std::result::Result<Box<WaveTimelineEditCandidate>, String> {
    (|| -> Result<Box<_>> {
        let plan: Plan = serde_json::from_str(plan).map_err(error)?;
        let compiled = plan.compile().map_err(error)?;
        let request = pinned_request(request, &plan, &compiled)?;
        let job_id = Uuid::parse_str(job_id).map_err(error)?;
        let hash = source_hash.parse().map_err(error)?;
        let denoised = if compiled.denoise {
            Some(checked(audio_edit_generate(
                catalog_path,
                &serde_json::to_string(&request).map_err(error)?,
                rendered,
                directory,
                source_hash,
                endpoint,
            ))?)
        } else {
            None
        };
        let sound_dir = Path::new(directory).join("generated");
        let sound = compiled
            .sound
            .as_ref()
            .map(|spec| generate_sound(spec, &sound_dir, endpoint))
            .transpose()?;
        Ok(Box::new(WaveTimelineEditCandidate {
            plan,
            request,
            source_hash: hash,
            input: rendered.into(),
            denoised,
            sound,
            sound_path: sound_dir.join("sound.wav"),
            job_id,
        }))
    })()
    .map_err(|e| e.message)
}

impl WaveTimelineEditCandidate {
    pub(crate) fn wave_timeline_edit_details(&self) -> std::result::Result<String, String> {
        let compiled = self.plan.compile().map_err(str::to_owned)?;
        let audio = self
            .denoised
            .as_ref()
            .and_then(|candidate| candidate.artifacts.first())
            .map_or(self.input.as_path(), |artifact| artifact.path.as_path());
        serde_json::to_string(&json!({
            "start_ms":compiled.start_ms,"end_ms":compiled.end_ms,"trim":compiled.trim,"denoise":compiled.denoise,"gain_delta":compiled.gain,
            "input_path":compiled.edits_selection().then_some(&self.input),"edited_path":compiled.edits_selection().then_some(audio),
            "audition_duration_ms":(compiled.end_ms - compiled.start_ms).min(MAX_AUDITION_MILLIS),
            "sound_path":self.sound.as_ref().map(|_| &self.sound_path),"sound_duration_ms":compiled.sound.map(|sound| u64::from(sound.duration_seconds)*1000),
            "placement":compiled.placement
        })).map_err(|e| e.to_string())
    }

    pub(crate) fn wave_timeline_edit_mix_source(
        &self,
        clip_id: &str,
    ) -> std::result::Result<SoundAssemblyClipSourceWire, String> {
        let candidate = self
            .denoised
            .as_ref()
            .ok_or("denoised candidate is missing")?;
        let artifact = candidate
            .artifacts
            .first()
            .ok_or("denoised audio is missing")?;
        Ok(unadjusted_assembly_source(
            clip_id,
            &artifact.path,
            u64::from(candidate.frames) / 48,
        ))
    }
}

pub(crate) fn audio_edit_timeline_accept(
    catalog_path: &str,
    candidate: &WaveTimelineEditCandidate,
    track_name: &str,
) -> std::result::Result<String, String> {
    (|| -> Result<String> {
        let catalog = catalog(catalog_path)?;
        let root = root_for(&catalog)?;
        let target = target(&candidate.request)?;
        let result = if let Some(sound) = &candidate.sound {
            echo_core::accept_generated_audio_with(
                &catalog,
                sound,
                &target.project_id.to_string(),
                false,
                |tx, id, installed| {
                    admit(tx, &root, candidate, Some(id), track_name, installed)
                        .map_err(|e| CoreError::new(CoreErrorKind::Other, e.message))
                },
            )
            .map_err(error)?
        } else {
            let mut installed = Vec::new();
            let result = catalog.with_transaction(|tx| {
                tx.execute(
                    "UPDATE catalog_meta SET value=value WHERE key='schema_version'",
                    [],
                )
                .map_err(error)?;
                let result = admit(tx, &root, candidate, None, track_name, &mut installed);
                if result.is_err() {
                    for path in installed.drain(..) {
                        let _ = fs::remove_file(path);
                    }
                }
                result
            });
            if result.is_err() {
                for path in installed {
                    let _ = fs::remove_file(path);
                }
            }
            result?
        };
        serde_json::to_string(&result).map_err(error)
    })()
    .map_err(|e| e.message)
}

fn admit(
    tx: &Transaction<'_>,
    root: &Path,
    candidate: &WaveTimelineEditCandidate,
    sound: Option<AssetId>,
    track_name: &str,
    installed: &mut Vec<PathBuf>,
) -> Result<Value> {
    let key = format!("wave.audio_edit.v1/adopted/timeline-{}", candidate.job_id);
    let consumed: bool = tx
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM catalog_meta WHERE key=?1)",
            [&key],
            |row| row.get(0),
        )
        .map_err(error)?;
    if consumed {
        return Err(error("this timeline proposal was already accepted"));
    }
    let (_, hash) = source_identity(tx, root, &candidate.request)?;
    if hash != candidate.source_hash {
        return Err(error("source changed; prepare a new proposal"));
    }
    let target = target(&candidate.request)?;
    let revision = target_revision(tx, target)?;
    let compiled = candidate.plan.compile().map_err(error)?;
    let mut ids = Vec::new();
    if let Some(denoised) = &candidate.denoised {
        ids = admit_sources(tx, root, denoised, installed)?;
        for id in &ids {
            echo_catalog::attach_project_material(
                tx,
                &target.project_id.to_string(),
                &id.to_string(),
            )?;
        }
    }
    let replaced = ids.first().copied();
    ids.extend(sound);
    let (document, clips) = arrange(
        revision.assembly,
        target,
        &compiled,
        replaced,
        sound,
        track_name,
    )?;
    let changed = compiled.edits_selection() || compiled.placement.is_some();
    let revision_id = if changed {
        echo_catalog::record_sound_assembly(tx, &document, now_millis())?.revision_id
    } else {
        revision.revision_id
    };
    let result = json!({"asset_ids":ids,"clip_ids":clips,"project_id":target.project_id,"revision_id":revision_id,"timeline_changed":changed});
    let receipt = json!({"result":result,"plan":candidate.plan,"target":target,"source_blake3":hash.to_string()});
    tx.execute(
        "INSERT INTO catalog_meta(key,value) VALUES(?1,?2)",
        params![key, receipt.to_string()],
    )
    .map_err(error)?;
    Ok(result)
}

#[cfg(test)]
mod tests;
