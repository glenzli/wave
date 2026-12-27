//! Wave's private, reviewable local Runtime audio transformation. Authoritative
//! source and revision checks, byte admission and timeline publication stay in Rust.
use crate::session::{SessionError, now_millis};
use echo_catalog::{
    AssetLookup, AssetRegistrationInput, Catalog, RegisterAsset, SoundAssemblyRevision,
};
use echo_domain::{
    AssemblyClipId, AssemblyTrackId, AssetId, ContentHash, DubbingMode, DubbingPlacement,
    SoundAssemblyId, SourceDisclosureKind, apply_audio_edit,
};
use rusqlite::{Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
};
use uuid::Uuid;

type Result<T> = std::result::Result<T, SessionError>;
mod denoise_transition;
pub(crate) mod timeline;

fn error(message: impl std::fmt::Display) -> SessionError {
    SessionError {
        message: message.to_string(),
    }
}
fn checked<T>(result: std::result::Result<T, String>) -> Result<T> {
    result.map_err(error)
}
fn catalog(path: &str) -> Result<Catalog> {
    let path = Path::new(path).canonicalize().map_err(error)?;
    let connection =
        rusqlite::Connection::open_with_flags(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
            .map_err(error)?;
    checked(crate::editor_session::verify_private(&connection))?;
    echo_catalog::open_catalog(&path).map_err(Into::into)
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct Target {
    project_id: SoundAssemblyId,
    revision_id: i64,
    track_id: AssemblyTrackId,
    clip_id: AssemblyClipId,
    start_ms: u64,
    end_ms: u64,
}
impl Target {
    fn placement(self) -> DubbingPlacement {
        DubbingPlacement {
            track_id: self.track_id,
            clip_id: Some(self.clip_id),
            start_ms: self.start_ms,
            end_ms: self.end_ms,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct Request {
    kind: String,
    asset_id: AssetId,
    adjustment_revision: i64,
    start_ms: u64,
    end_ms: u64,
    target: Option<Target>,
}
impl Request {
    fn duration(&self) -> Result<u64> {
        let duration = self.range_duration()?;
        if duration > 60_000 {
            return Err(error("select a range of up to 60 seconds"));
        }
        Ok(duration)
    }
    fn range_duration(&self) -> Result<u64> {
        if !matches!(
            self.kind.as_str(),
            "denoise" | "restore" | "separate_vocals"
        ) || self.adjustment_revision < 0
        {
            return Err(error("invalid local audio edit request"));
        }
        self.end_ms
            .checked_sub(self.start_ms)
            .filter(|&v| v > 0)
            .ok_or_else(|| error("select a positive audio range"))
    }
    fn roles(&self) -> &'static [&'static str] {
        if self.kind == "separate_vocals" {
            &["vocals", "accompaniment"]
        } else {
            &["enhanced"]
        }
    }
}

#[derive(Debug, Clone, Serialize)]
struct Artifact {
    role: String,
    path: PathBuf,
    sha256: String,
    blake3: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    edge_transition: Option<denoise_transition::Evidence>,
}
#[derive(Debug)]
pub struct WaveAudioEditCandidate {
    request: Request,
    source_hash: ContentHash,
    input_sha256: String,
    frames: u32,
    runtime: echo_core::RuntimeProvenance,
    artifacts: Vec<Artifact>,
    directory: PathBuf,
    audition_path: PathBuf,
    job_id: String,
}

fn root_for(catalog: &Catalog) -> Result<PathBuf> {
    catalog
        .path()
        .parent()
        .ok_or_else(|| error("missing private project root"))?
        .canonicalize()
        .map_err(error)
}
fn source_identity(
    tx: &Transaction<'_>,
    root: &Path,
    request: &Request,
) -> Result<(PathBuf, ContentHash)> {
    request.range_duration()?;
    let asset = match echo_catalog::find_by_id(tx, request.asset_id)? {
        AssetLookup::Found(asset) => asset,
        AssetLookup::NotFound => return Err(error("source no longer exists")),
    };
    let original = &asset.original;
    let path = root.join(&original.path).canonicalize().map_err(error)?;
    if !path.starts_with(root)
        || echo_core::hash_file(&path).map_err(error)? != original.content_hash
    {
        return Err(error("source bytes changed; reopen the source"));
    }
    let duration = original
        .duration_millis
        .ok_or_else(|| error("source duration is unavailable"))?;
    if let Some(target) = request.target {
        let revision = target_revision(tx, target)?;
        let clip = revision
            .assembly
            .tracks()
            .iter()
            .find(|t| t.id() == target.track_id)
            .and_then(|t| t.clips().iter().find(|clip| clip.id() == target.clip_id))
            .ok_or_else(|| error("target clip missing"))?;
        if clip.asset_id() != request.asset_id
            || clip.adjustment_revision_id() != request.adjustment_revision
            || request.start_ms
                != clip.source_start_millis() + target.start_ms - clip.timeline_start_millis()
            || request.end_ms
                != clip.source_start_millis() + target.end_ms - clip.timeline_start_millis()
        {
            return Err(error("selection no longer matches its pinned source"));
        }
        let prepared_duration = if request.adjustment_revision == 0 {
            duration
        } else {
            echo_catalog::adjustment_graph_at_revision(
                tx,
                request.asset_id,
                request.adjustment_revision,
            )?
            .ok_or_else(|| error("source adjustment revision is unavailable"))?
            .graph
            .edit_timeline()
            .output_duration_millis()
        };
        if request.end_ms > prepared_duration {
            return Err(error("selection exceeds its prepared source"));
        }
    } else {
        let latest = echo_catalog::latest_adjustment_graph(tx, request.asset_id)?;
        if latest.as_ref().map_or(0, |r| r.revision_id) != request.adjustment_revision
            || request.end_ms > duration
        {
            return Err(error("source edit changed; reselect the source"));
        }
    }
    Ok((path, original.content_hash))
}
fn target_revision(tx: &Transaction<'_>, target: Target) -> Result<SoundAssemblyRevision> {
    let revision = echo_catalog::latest_sound_assembly(tx, target.project_id)?
        .ok_or_else(|| error("assembly is unavailable"))?;
    if revision.revision_id != target.revision_id {
        return Err(error("timeline changed; request a new audio edit"));
    }
    let active: bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM sound_assemblies WHERE id=?1 AND archived_at_millis IS NULL)",[target.project_id.to_string()],|r|r.get(0)).map_err(error)?;
    if !active {
        return Err(error("assembly is no longer active"));
    }
    checked(
        target
            .placement()
            .validate(&revision.assembly, DubbingMode::Replace),
    )?;
    Ok(revision)
}

/// Resolve preflight against the exact private source, before native decoding.
pub(crate) fn audio_edit_preflight(
    catalog_path: &str,
    request: &str,
) -> std::result::Result<String, String> {
    (|| -> Result<String> {
        let request: Request = serde_json::from_str(request).map_err(error)?;
        request.duration()?;
        let catalog = catalog(catalog_path)?;
        let root = root_for(&catalog)?;
        let (path, hash) = catalog.with_transaction(|tx| source_identity(tx, &root, &request))?;
        serde_json::to_string(&json!({"path":path,"source_blake3":hash.to_string()})).map_err(error)
    })()
    .map_err(|e| e.message)
}

/// The input file is a private selection rendered by the normal audio engine.
/// The SDK verifies returned float32 candidate geometry and local zero-cost Job.
pub(crate) fn audio_edit_generate(
    catalog_path: &str,
    request: &str,
    rendered: &str,
    directory: &str,
    expected_hash: &str,
    endpoint: &str,
) -> std::result::Result<Box<WaveAudioEditCandidate>, String> {
    (|| -> Result<Box<WaveAudioEditCandidate>> {
        let request: Request = serde_json::from_str(request).map_err(error)?;
        let catalog = catalog(catalog_path)?;
        let root = root_for(&catalog)?;
        let (_, source_hash) =
            catalog.with_transaction(|tx| source_identity(tx, &root, &request))?;
        if source_hash.to_string() != expected_hash {
            return Err(error("source changed during preparation"));
        }
        let directory = Path::new(directory).canonicalize().map_err(error)?;
        let input = Path::new(rendered).canonicalize().map_err(error)?;
        if input.parent() != Some(directory.as_path())
            || input.file_name().and_then(|s| s.to_str()) != Some("selection.wav")
        {
            return Err(error(
                "prepared selection is outside the private candidate folder",
            ));
        }
        let result = echo_core::edit_audio_selection(
            &input,
            &request.kind,
            echo_core::InferRuntimeConfig {
                base_url: endpoint.into(),
                credential_path: echo_core::infer_runtime_credential_path().unwrap_or_default(),
            },
        )
        .map_err(error)?;
        let duration = request.duration()?;
        if result.geometry.sample_rate_hz != 48000
            || result.geometry.channels != 2
            || u64::from(result.geometry.frames) != duration * 48
        {
            return Err(error(
                "model result does not match the exact selected interval",
            ));
        }
        let mut artifacts = Vec::with_capacity(result.artifacts.len());
        for artifact in result.artifacts {
            if !request.roles().contains(&artifact.role.as_str()) {
                return Err(error("unexpected audio edit role"));
            }
            let (wav, sha256, edge_transition) =
                if request.kind == "denoise" && request.target.is_some() {
                    let (wav, frames_per_edge) = denoise_transition::blend(
                        &input,
                        &result.input_sha256,
                        &artifact.wav,
                        result.geometry.frames,
                    )?;
                    let sha256 = denoise_transition::sha256(&wav);
                    let evidence = denoise_transition::Evidence {
                        frames_per_edge,
                        model_output_sha256: artifact.sha256,
                    };
                    (wav, sha256, Some(evidence))
                } else {
                    (artifact.wav, artifact.sha256, None)
                };
            let path = directory.join(format!("{}.wav", artifact.role));
            let mut file = fs::OpenOptions::new()
                .create_new(true)
                .write(true)
                .open(&path)
                .map_err(error)?;
            file.write_all(&wav).map_err(error)?;
            file.sync_all().map_err(error)?;
            let blake3 = blake3::hash(&wav).to_hex().to_string();
            artifacts.push(Artifact {
                role: artifact.role,
                path,
                sha256,
                blake3,
                edge_transition,
            });
        }
        let job_id = result.runtime.job.id.clone();
        Ok(Box::new(WaveAudioEditCandidate {
            request,
            source_hash,
            input_sha256: result.input_sha256,
            frames: result.geometry.frames,
            runtime: result.runtime,
            artifacts,
            directory,
            audition_path: input,
            job_id,
        }))
    })()
    .map_err(|e| e.message)
}
impl WaveAudioEditCandidate {
    pub(crate) fn wave_audio_edit_details(&self) -> std::result::Result<String, String> {
        let details = json!({"request":self.request,"input_path":self.audition_path,"duration_ms":self.frames/48,
            "source_blake3":self.source_hash.to_string(),"input_sha256":self.input_sha256,
            "geometry":{"sample_rate_hz":48000,"channels":2,"frames":self.frames},
            "artifacts":self.artifacts,"runtime":self.runtime});
        serde_json::to_string(&details).map_err(|e| e.to_string())
    }
}

fn owned_source(
    tx: &Transaction<'_>,
    root: &Path,
    candidate: &WaveAudioEditCandidate,
    artifact: &Artifact,
    kinds: &[SourceDisclosureKind],
    installed: &mut Vec<PathBuf>,
) -> Result<AssetId> {
    let path = artifact.path.canonicalize().map_err(error)?;
    if path.parent() != Some(candidate.directory.as_path())
        || echo_core::hash_file(&path).map_err(error)?.to_string() != artifact.blake3
    {
        return Err(error("candidate audio changed; generate again"));
    }
    let hash: ContentHash = artifact.blake3.parse().map_err(error)?;
    let probe = echo_bridge::probe(&path).map_err(|e| error(e.message))?;
    if !probe.has_audio
        || probe.duration_millis != candidate.request.duration()?
        || probe.sample_rate != 48000
        || probe.channel_count != 2
    {
        return Err(error("candidate audio geometry is invalid"));
    }
    let original = echo_catalog::find_by_content_hash(tx, hash)?;
    let id = if let AssetLookup::Found(asset) = original {
        let owned = root
            .join(&asset.original.path)
            .canonicalize()
            .map_err(error)?;
        if !owned.starts_with(root)
            || echo_core::hash_file(&owned).map_err(error)? != hash
            || asset.original.duration_millis != Some(probe.duration_millis)
        {
            return Err(error("existing source has conflicting audio bytes"));
        }
        let summary = echo_catalog::asset_source_disclosure(tx, asset.id)?;
        // Do not attach an AI processing label to previously admitted original
        // bytes. A duplicate already verified as processed may be reused.
        if !summary.sources.iter().any(|source| {
            source.audio_edit.is_some()
                && kinds
                    .iter()
                    .all(|kind| source.spans.iter().any(|span| span.kind == *kind))
        }) {
            return Err(error(
                "candidate matches an existing recording without AI processing provenance",
            ));
        }
        asset.id
    } else {
        let relative = Path::new("media")
            .join(&artifact.blake3)
            .join(format!("ai-{}.wav", artifact.role));
        let destination = root.join(&relative);
        let parent = destination
            .parent()
            .ok_or_else(|| error("missing project media directory"))?;
        fs::create_dir_all(parent).map_err(error)?;
        if !parent.canonicalize().map_err(error)?.starts_with(root) {
            return Err(error("project media is outside its private directory"));
        }
        let staging = parent.join(format!(".{}.part", Uuid::new_v4()));
        let copied = (|| -> Result<()> {
            fs::copy(&path, &staging).map_err(error)?;
            if echo_core::hash_file(&staging).map_err(error)? != hash {
                return Err(error("candidate changed during admission"));
            }
            fs::File::open(&staging)
                .and_then(|f| f.sync_all())
                .map_err(error)?;
            match fs::hard_link(&staging, &destination) {
                Ok(()) => installed.push(destination.clone()),
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                    if echo_core::hash_file(&destination).map_err(error)? != hash {
                        return Err(error("conflicting owned media"));
                    }
                }
                Err(e) => return Err(error(e)),
            }
            Ok(())
        })();
        let _ = fs::remove_file(staging);
        copied?;
        let asset = match echo_catalog::register_asset(
            tx,
            &AssetRegistrationInput {
                content_hash: hash,
                path: &relative,
                size_bytes: fs::metadata(&destination).map_err(error)?.len(),
                codec: Some(&probe.codec_name),
                duration_millis: Some(probe.duration_millis),
                recorded_at_millis: None,
                imported_at_millis: now_millis(),
            },
        )? {
            RegisterAsset::Created(asset) => asset,
            RegisterAsset::Existed(_) => return Err(error("candidate source identity changed")),
        };
        echo_catalog::set_sound_membership(
            tx,
            &asset.id.to_string(),
            false,
            false,
            if artifact.role == "vocals" {
                "voice"
            } else {
                ""
            },
        )?;
        echo_catalog::record_source_metadata(
            tx,
            asset.id,
            &echo_catalog::SourceMetadata {
                container_format: probe.container_format,
                sample_rate: probe.sample_rate,
                channel_count: probe.channel_count,
                entries: vec![echo_catalog::SourceMetadataEntry {
                    key: "title".into(),
                    value: match artifact.role.as_str() {
                        "vocals" => "AI vocals",
                        "accompaniment" => "AI accompaniment",
                        _ if candidate.request.kind == "denoise" => "AI denoised",
                        _ => "AI restored",
                    }
                    .into(),
                }],
            },
            None,
        )?;
        asset.id
    };
    let receipt = json!({"schema":"wave.audio-edit-source/1","kind":candidate.request.kind,"role":artifact.role,
        "source_asset_id":candidate.request.asset_id,"source_blake3":candidate.source_hash.to_string(),"source_revision":candidate.request.adjustment_revision,
        "range":{"start_ms":candidate.request.start_ms,"end_ms":candidate.request.end_ms},"target":candidate.request.target,
        "geometry":{"sample_rate_hz":48000,"channels":2,"frames":candidate.frames},
        "input_sha256":candidate.input_sha256,"output_sha256":artifact.sha256,"output_blake3":artifact.blake3,
        "edge_transition":artifact.edge_transition,"disclosure_kinds":kinds,"runtime":candidate.runtime});
    echo_catalog::record_audio_edit_receipt(tx, id, &receipt)?;
    Ok(id)
}

/// Every output in the candidate set and the optional exact timeline edit
/// enter the private Catalog in one transaction. One job is consumed once.
pub(crate) fn audio_edit_accept(
    catalog_path: &str,
    candidate: &WaveAudioEditCandidate,
    placement: &str,
    added_track_name: &str,
) -> std::result::Result<String, String> {
    (|| -> Result<String> {
        if !matches!(placement, "material" | "replace")
            || (placement == "replace" && candidate.request.target.is_none())
            || added_track_name.trim().is_empty()
        {
            return Err(error("invalid audio edit destination"));
        }
        let catalog = catalog(catalog_path)?;
        let root = root_for(&catalog)?;
        let mut installed = Vec::new();
        let result = catalog.with_transaction(|tx| {
            admit_edit(
                tx,
                &root,
                candidate,
                placement,
                added_track_name,
                &mut installed,
            )
        });
        if result.is_err() {
            for path in installed {
                let _ = fs::remove_file(path);
            }
        }
        let result = result?;
        serde_json::to_string(&result).map_err(error)
    })()
    .map_err(|e| e.message)
}

fn admit_edit(
    tx: &Transaction<'_>,
    root: &Path,
    candidate: &WaveAudioEditCandidate,
    placement: &str,
    added_track_name: &str,
    installed: &mut Vec<PathBuf>,
) -> Result<Value> {
    let (_, hash) = source_identity(tx, root, &candidate.request)?;
    if hash != candidate.source_hash {
        return Err(error("source changed; make a new candidate"));
    }
    let key = format!("wave.audio_edit.v1/adopted/{}", candidate.job_id);
    let consumed: bool = tx
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM catalog_meta WHERE key=?1)",
            [&key],
            |r| r.get(0),
        )
        .map_err(error)?;
    if consumed {
        return Err(error("audio edit candidate was already accepted"));
    }
    let ids = admit_sources(tx, root, candidate, installed)?;
    if let Some(target) = candidate.request.target {
        for id in &ids {
            echo_catalog::attach_project_material(
                tx,
                &target.project_id.to_string(),
                &id.to_string(),
            )?;
        }
    }
    let result = if placement == "replace" {
        let target = candidate
            .request
            .target
            .ok_or_else(|| error("missing timeline placement"))?;
        let revision = target_revision(tx, target)?;
        let processed = checked(apply_audio_edit(
            &revision.assembly,
            target.placement(),
            &ids,
            added_track_name,
        ))?;
        let saved = echo_catalog::record_sound_assembly(tx, &processed.document, now_millis())?;
        json!({"asset_ids":ids,"project_id":target.project_id,"revision_id":saved.revision_id,"clip_ids":processed.clip_ids})
    } else {
        json!({"asset_ids":ids})
    };
    let mut receipt = result.clone();
    receipt["request"] = serde_json::to_value(&candidate.request).map_err(error)?;
    receipt["runtime"] = serde_json::to_value(&candidate.runtime).map_err(error)?;
    receipt["input_sha256"] = json!(candidate.input_sha256);
    receipt["outputs"] = json!(
        candidate
            .artifacts
            .iter()
            .map(|a| json!({"role":a.role,"sha256":a.sha256,"blake3":a.blake3}))
            .collect::<Vec<_>>()
    );
    tx.execute(
        "INSERT INTO catalog_meta(key,value) VALUES(?1,?2)",
        params![key, receipt.to_string()],
    )
    .map_err(error)?;
    Ok(result)
}

fn admit_sources(
    tx: &Transaction<'_>,
    root: &Path,
    candidate: &WaveAudioEditCandidate,
    installed: &mut Vec<PathBuf>,
) -> Result<Vec<AssetId>> {
    let mut kinds = vec![SourceDisclosureKind::AiProcessed];
    for source in echo_catalog::asset_source_disclosure(tx, candidate.request.asset_id)?.sources {
        for span in source.spans {
            if !kinds.contains(&span.kind) {
                kinds.push(span.kind);
            }
        }
    }
    let mut ids = Vec::new();
    for artifact in &candidate.artifacts {
        ids.push(owned_source(
            tx, root, candidate, artifact, &kinds, installed,
        )?);
    }
    Ok(ids)
}

#[cfg(test)]
mod tests;
