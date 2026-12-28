//! Prepare the optional media for a revision-pinned plan and admit its mix
//! edits and sources in one Catalog transaction after native review.
use super::{
    Request, Result, Target, WaveAudioEditCandidate, admit_sources, audio_edit_generate, catalog,
    checked, error, now_millis, root_for, source_identity, target_revision,
};
use crate::ffi::SoundAssemblyClipSourceWire;
use crate::session::unadjusted_assembly_source;
use crate::timeline_plan::{Compiled, DialogueRange, Plan, Replacement, Sound};
use echo_catalog::{AssetLookup, Catalog};
use echo_core::{
    CoreError, CoreErrorKind, GeneratedAudioCandidate, InferRuntimeConfig, SoundMaterialModel,
    SoundMaterialSpec,
};
use echo_domain::{AssemblyClipId, AssetId, ContentHash, SoundAssembly};
use rusqlite::{Transaction, params};
use serde_json::{Value, json};
use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
};
use uuid::Uuid;

const MAX_AUDITION_MILLIS: u64 = 60_000;

pub(crate) mod pending_review;

#[derive(Debug)]
pub struct WaveTimelineEditCandidate {
    plan: Plan,
    request: Request,
    source_hash: ContentHash,
    input: PathBuf,
    denoised: Option<Box<WaveAudioEditCandidate>>,
    material: Option<TimelineMaterial>,
    job_id: Uuid,
    dialogue: bool,
    restored_denoise: bool,
}

#[derive(Debug)]
enum TimelineMaterial {
    Generated {
        candidate: Box<GeneratedAudioCandidate>,
        path: PathBuf,
    },
    Existing(PinnedMaterial),
}

impl TimelineMaterial {
    fn path(&self) -> &Path {
        match self {
            Self::Generated { path, .. } => path,
            Self::Existing(material) => &material.path,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct PinnedMaterial {
    id: AssetId,
    path: PathBuf,
    hash: ContentHash,
    duration_ms: u64,
}

/// Candidates keep their original project revision until the selected
/// repairs can be admitted as one arrangement change.
pub struct WaveDialogueCandidates(Vec<WaveTimelineEditCandidate>);

pub(crate) fn wave_dialogue_candidates() -> Box<WaveDialogueCandidates> {
    Box::new(WaveDialogueCandidates(Vec::new()))
}

impl WaveDialogueCandidates {
    pub(crate) fn wave_dialogue_push(
        &mut self,
        candidate: Box<WaveTimelineEditCandidate>,
    ) -> std::result::Result<(), String> {
        let compiled = candidate.plan.compile().map_err(str::to_owned)?;
        let next = target(&candidate.request).map_err(|e| e.message)?;
        if !candidate.dialogue
            || compiled.trim
            || compiled.sound.is_some()
            || !compiled.edits_selection()
            || self.0.len() >= 24
            || self.0.iter().any(|item| {
                let old = item
                    .request
                    .target
                    .expect("dialogue candidates have a target");
                old.project_id != next.project_id
                    || old.revision_id != next.revision_id
                    || (old.clip_id == next.clip_id && item.plan.overlaps(&candidate.plan))
            })
        {
            return Err(
                "dialogue repairs must use nonoverlapping ranges in one saved project".into(),
            );
        }
        self.0.push(*candidate);
        Ok(())
    }

    pub(crate) fn wave_dialogue_mix_source(
        &self,
        index: u32,
        clip_id: &str,
    ) -> std::result::Result<SoundAssemblyClipSourceWire, String> {
        self.0
            .get(index as usize)
            .ok_or("unknown dialogue repair")?
            .wave_timeline_edit_mix_source(clip_id)
    }

    fn selected(&self, indices: &[u32]) -> Result<Vec<SelectedRepair<'_>>> {
        if indices.is_empty() || indices.iter().collect::<BTreeSet<_>>().len() != indices.len() {
            return Err(error("choose at least one distinct dialogue repair"));
        }
        let mut repairs = indices
            .iter()
            .map(|&index| {
                let candidate = self
                    .0
                    .get(index as usize)
                    .ok_or_else(|| error("unknown dialogue repair"))?;
                Ok(SelectedRepair {
                    index,
                    candidate,
                    target: target(&candidate.request)?,
                })
            })
            .collect::<Result<Vec<_>>>()?;
        // An internal split leaves the original ID on the left fragment.
        repairs.sort_by_key(|repair| std::cmp::Reverse(repair.target.start_ms));
        Ok(repairs)
    }
}

struct SelectedRepair<'a> {
    index: u32,
    candidate: &'a WaveTimelineEditCandidate,
    target: Target,
}

fn clip_end(document: &SoundAssembly, target: Target) -> Result<u64> {
    document
        .tracks()
        .iter()
        .find(|track| track.id() == target.track_id)
        .and_then(|track| {
            track
                .clips()
                .iter()
                .find(|clip| clip.id() == target.clip_id)
        })
        .map(|clip| clip.timeline_end_millis())
        .ok_or_else(|| error("target clip missing"))
}

fn arrange_dialogue(
    mut document: SoundAssembly,
    repairs: &[SelectedRepair<'_>],
    replacements: impl IntoIterator<Item = Option<AssetId>>,
) -> Result<(SoundAssembly, Vec<AssemblyClipId>)> {
    let original_ends = repairs
        .iter()
        .map(|repair| clip_end(&document, repair.target))
        .collect::<Result<Vec<_>>>()?;
    let mut clips = Vec::with_capacity(repairs.len());
    for ((repair, original_end), replacement) in repairs.iter().zip(original_ends).zip(replacements)
    {
        let compiled = repair.candidate.plan.compile().map_err(error)?;
        let edit = checked(document.edit_dialogue_selection(
            repair.target.placement(),
            replacement,
            compiled.gain,
            original_end,
        ))?;
        clips.push(edit.clip_ids[0]);
        document = edit.document;
    }
    Ok((document, clips))
}

pub(crate) fn audio_edit_dialogue_preview(
    catalog_path: &str,
    candidates: &WaveDialogueCandidates,
    indices: &[u32],
) -> std::result::Result<String, String> {
    (|| -> Result<String> {
        let repairs = candidates.selected(indices)?;
        let base = repairs[0].target;
        let catalog = catalog(catalog_path)?;
        let document = catalog.with_transaction(|tx| -> Result<_> { Ok(target_revision(tx, base)?.assembly) })?;
        let (document, clips) = arrange_dialogue(document, &repairs, repairs.iter().map(|repair| {
            repair.candidate.denoised.as_ref().map(|_| AssetId::new())
        }))?;
        let tracks: Vec<_> = document.tracks().iter().filter(|track| repairs.iter().any(|repair| repair.target.track_id == track.id()))
            .map(|track| json!({"track_id":track.id(),"clips":track.clips()})).collect();
        let replacements: Vec<_> = repairs.iter().zip(clips).filter(|(repair, _)| repair.candidate.denoised.is_some())
            .map(|(repair, clip)| json!({"index":repair.index,"clip_id":clip})).collect();
        serde_json::to_string(&json!({"project_id":base.project_id,"revision_id":base.revision_id,"tracks":tracks,"replacements":replacements})).map_err(error)
    })().map_err(|e| e.message)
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
    dialogue_end: Option<u64>,
) -> Result<(SoundAssembly, Vec<AssemblyClipId>)> {
    if compiled.replacement.is_some() {
        let material = sound.ok_or_else(|| error("replacement material is missing"))?;
        let edit = checked(document.replace_sound_material(target.placement(), material))?;
        return Ok((edit.document, edit.clip_ids));
    }
    let mut ids = Vec::new();
    if compiled.edits_selection() {
        let placement = target.placement();
        let batch = checked(if let Some(original_end) = dialogue_end {
            document.edit_dialogue_selection(placement, denoised, compiled.gain, original_end)
        } else {
            document.edit_clip_selection(placement, compiled.trim, denoised, compiled.gain)
        })?;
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
    dialogue: bool,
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
            let dialogue_end = dialogue
                .then(|| clip_end(&base.assembly, target))
                .transpose()?;
            let proposed_material = match compiled.replacement {
                Some(Replacement::Material(id)) => Some(id),
                _ => compiled.sound.as_ref().map(|_| AssetId::new()),
            };
            let (proposed, edited_ids) = arrange(
                base.assembly,
                target,
                &compiled,
                compiled.denoise.then(AssetId::new),
                proposed_material,
                "Sound effects",
                dialogue_end,
            )?;
            let mix_preview = if !dialogue
                && !compiled.trim
                && (compiled.replacement.is_some()
                    || (compiled.edits_selection() && compiled.sound.is_none()))
            {
                proposed
                    .tracks()
                    .iter()
                    .find(|track| track.id() == target.track_id)
                    .map(|track| json!({
                        "project_id": target.project_id,
                        "revision_id": target.revision_id,
                        "tracks": [{"track_id":track.id(),"clips":track.clips()}],
                        "replacement_clip_id": edited_ids.first().filter(|_| compiled.denoise),
                        "material_clip_id": edited_ids.first().filter(|_| compiled.replacement.is_some()),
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
            "prepare_audio": compiled.edits_selection() && (!dialogue || compiled.denoise),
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
        ambience: sound.ambience,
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

fn pin_material(
    tx: &Transaction<'_>,
    root: &Path,
    id: AssetId,
    minimum_duration: u64,
) -> Result<PinnedMaterial> {
    // The verified private editor catalog contains only the working project's
    // sources. A newly imported source need not be placed on a track first.
    let AssetLookup::Found(asset) = echo_catalog::find_by_id(tx, id)? else {
        return Err(error("replacement material is unavailable"));
    };
    let original = asset.original;
    let duration_ms = original
        .duration_millis
        .filter(|duration| *duration >= minimum_duration)
        .ok_or_else(|| error("replacement material is shorter than the selected range"))?;
    let path = root.join(original.path).canonicalize().map_err(error)?;
    if !path.starts_with(root)
        || echo_core::hash_file(&path).map_err(error)? != original.content_hash
    {
        return Err(error("replacement material bytes changed"));
    }
    Ok(PinnedMaterial {
        id,
        path,
        hash: original.content_hash,
        duration_ms,
    })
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
    dialogue: bool,
    review_id: &str,
) -> std::result::Result<Box<WaveTimelineEditCandidate>, String> {
    (|| -> Result<Box<_>> {
        let plan: Plan = serde_json::from_str(plan).map_err(error)?;
        let compiled = plan.compile().map_err(error)?;
        let request = pinned_request(request, &plan, &compiled)?;
        let job_id = Uuid::parse_str(job_id).map_err(error)?;
        let hash = source_hash.parse().map_err(error)?;
        let resumed = if dialogue && compiled.denoise && !review_id.is_empty() {
            pending_review::resume(
                catalog_path,
                review_id,
                &plan,
                &request,
                hash,
                Path::new(directory),
                Path::new(rendered),
            )
            .ok()
            .flatten()
        } else {
            None
        };
        let restored_denoise = resumed.is_some();
        let denoised = if compiled.denoise {
            if let Some(candidate) = resumed {
                Some(candidate)
            } else {
                Some(checked(audio_edit_generate(
                    catalog_path,
                    &serde_json::to_string(&request).map_err(error)?,
                    rendered,
                    directory,
                    source_hash,
                    endpoint,
                ))?)
            }
        } else {
            None
        };
        let material = if let Some(Replacement::Material(id)) = compiled.replacement {
            let catalog = catalog(catalog_path)?;
            let root = root_for(&catalog)?;
            let target = target(&request)?;
            Some(TimelineMaterial::Existing(catalog.with_transaction(
                |tx| -> Result<_> {
                    target_revision(tx, target)?;
                    pin_material(tx, &root, id, target.end_ms - target.start_ms)
                },
            )?))
        } else if let Some(spec) = &compiled.sound {
            let sound_dir = Path::new(directory).join("generated");
            Some(TimelineMaterial::Generated {
                candidate: Box::new(generate_sound(spec, &sound_dir, endpoint)?),
                path: sound_dir.join("sound.wav"),
            })
        } else {
            None
        };
        Ok(Box::new(WaveTimelineEditCandidate {
            plan,
            request,
            source_hash: hash,
            input: rendered.into(),
            denoised,
            material,
            job_id,
            dialogue,
            restored_denoise,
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
            "restored_denoise":self.restored_denoise,
            "sound_path":self.material.as_ref().map(TimelineMaterial::path),"sound_duration_ms":compiled.sound.map(|sound| u64::from(sound.duration_seconds)*1000),
            "placement":compiled.placement,"replace_sound":compiled.replacement.is_some(),
            "replacement_asset_id":match compiled.replacement { Some(Replacement::Material(id)) => Some(id), _ => None }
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

    pub(crate) fn wave_timeline_edit_material_mix_source(
        &self,
        clip_id: &str,
    ) -> std::result::Result<SoundAssemblyClipSourceWire, String> {
        let (path, duration) = match &self.material {
            Some(TimelineMaterial::Generated { candidate, path }) => (
                path,
                u64::from(
                    candidate
                        .sound_effect_frames()
                        .ok_or("generated sound is missing")?,
                ) / 48,
            ),
            Some(TimelineMaterial::Existing(material)) => (&material.path, material.duration_ms),
            None => return Err("replacement material is missing".into()),
        };
        Ok(unadjusted_assembly_source(clip_id, path, duration))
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
        let result = if let Some(TimelineMaterial::Generated {
            candidate: sound, ..
        }) = &candidate.material
        {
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
            admit_local(&catalog, |tx, installed| {
                admit(tx, &root, candidate, None, track_name, installed)
            })?
        };
        serde_json::to_string(&result).map_err(error)
    })()
    .map_err(|e| e.message)
}

fn admit_local<T>(
    catalog: &Catalog,
    operation: impl FnOnce(&Transaction<'_>, &mut Vec<PathBuf>) -> Result<T>,
) -> Result<T> {
    let mut installed = Vec::new();
    let result = catalog.with_transaction(|tx| {
        tx.execute(
            "UPDATE catalog_meta SET value=value WHERE key='schema_version'",
            [],
        )
        .map_err(error)?;
        let result = operation(tx, &mut installed);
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
    result
}

pub(crate) fn audio_edit_dialogue_accept(
    catalog_path: &str,
    candidates: &WaveDialogueCandidates,
    indices: &[u32],
) -> std::result::Result<String, String> {
    (|| -> Result<String> {
        let selected = candidates.selected(indices)?;
        let catalog = catalog(catalog_path)?;
        let root = root_for(&catalog)?;
        let base = selected[0].target;
        let result = admit_local(&catalog, |tx, installed| {
            let document = target_revision(tx, base)?.assembly;
            let mut receipts = selected
                .iter()
                .map(|repair| admit_materials(tx, &root, repair.candidate, installed))
                .collect::<Result<Vec<_>>>()?;
            let (document, edits) = arrange_dialogue(
                document,
                &selected,
                receipts
                    .iter()
                    .map(|receipt| receipt.assets.first().copied()),
            )?;
            let revision_id =
                echo_catalog::record_sound_assembly(tx, &document, now_millis())?.revision_id;
            let mut asset_ids = Vec::new();
            let mut applied_clip_ids = BTreeSet::new();
            let mut applied_dialogue_ranges = Vec::new();
            for ((repair, receipt), &clip) in selected.iter().zip(&mut receipts).zip(&edits) {
                receipt.clips.push(clip);
                receipt.record(tx, &repair.candidate.plan, revision_id)?;
                asset_ids.append(&mut receipt.assets);
                let clip_id = receipt.target.clip_id.to_string();
                applied_clip_ids.insert(clip_id.clone());
                applied_dialogue_ranges.push(DialogueRange {
                    clip_id,
                    start_ms: receipt.target.start_ms,
                    end_ms: receipt.target.end_ms,
                });
            }
            Ok(
                json!({"asset_ids":asset_ids,"clip_ids":edits,"applied_clip_ids":applied_clip_ids,
                "applied_dialogue_ranges":applied_dialogue_ranges,
                "project_id":base.project_id,"revision_id":revision_id,"timeline_changed":true}),
            )
        })?;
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
    let target = target(&candidate.request)?;
    let mut receipt = admit_materials(tx, root, candidate, installed)?;
    let document = target_revision(tx, target)?.assembly;
    let compiled = candidate.plan.compile().map_err(error)?;
    let denoised = receipt.assets.first().copied();
    let sound = if let Some(TimelineMaterial::Existing(material)) = &candidate.material {
        let verified = pin_material(tx, root, material.id, target.end_ms - target.start_ms)?;
        if verified != *material {
            return Err(error(
                "replacement material changed; prepare a new proposal",
            ));
        }
        Some(material.id)
    } else {
        sound
    };
    receipt.assets.extend(sound);
    let (document, clips) = arrange(
        document, target, &compiled, denoised, sound, track_name, None,
    )?;
    receipt.clips = clips;
    let revision_id = if receipt.changed {
        echo_catalog::record_sound_assembly(tx, &document, now_millis())?.revision_id
    } else {
        target.revision_id
    };
    receipt.record(tx, &candidate.plan, revision_id)
}

struct TimelineReceipt {
    key: String,
    target: Target,
    hash: ContentHash,
    assets: Vec<AssetId>,
    clips: Vec<AssemblyClipId>,
    changed: bool,
}

impl TimelineReceipt {
    fn record(&self, tx: &Transaction<'_>, plan: &Plan, revision_id: i64) -> Result<Value> {
        let result = json!({"asset_ids":self.assets,"clip_ids":self.clips,"project_id":self.target.project_id,
            "revision_id":revision_id,"timeline_changed":self.changed});
        let receipt = json!({"result":result,"plan":plan,"target":self.target,"source_blake3":self.hash.to_string()});
        tx.execute(
            "INSERT INTO catalog_meta(key,value) VALUES(?1,?2)",
            params![self.key, receipt.to_string()],
        )
        .map_err(error)?;
        Ok(result)
    }
}

fn admit_materials(
    tx: &Transaction<'_>,
    root: &Path,
    candidate: &WaveTimelineEditCandidate,
    installed: &mut Vec<PathBuf>,
) -> Result<TimelineReceipt> {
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
    let changed = compiled.edits_selection()
        || compiled.placement.is_some()
        || compiled.replacement.is_some();
    Ok(TimelineReceipt {
        key,
        target,
        hash,
        assets: ids,
        clips: Vec::new(),
        changed,
    })
}

#[cfg(test)]
mod tests;
