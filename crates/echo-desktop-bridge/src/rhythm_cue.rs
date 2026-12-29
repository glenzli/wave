//! Revision-scoped Rhythm cue requests and atomic, non-destructive stem adoption.
mod protocol;

use crate::session::{LibrarySession, SessionError, now_millis};
use echo_catalog::{AssetLookup, AssetRegistrationInput, RegisterAsset, SoundAssemblyRevision};
use echo_domain::{
    AssemblyClip, AssemblyClipId, AssemblySourceRole, AssemblyTrack, AssemblyTrackId, AssetId,
    ContentHash, FadeCurve, SoundAssembly, SoundAssemblyId,
};
use protocol::{Package, Request};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    fs,
    io::Write,
    path::{Path, PathBuf},
    sync::atomic::{AtomicBool, Ordering},
};
use uuid::Uuid;

type Result<T> = std::result::Result<T, SessionError>;
const PREFIX: &str = "wave_rhythm_cue_v1/";

#[derive(Default)]
pub(crate) struct RhythmCueCancel(AtomicBool);

impl RhythmCueCancel {
    pub(crate) fn cancel(&self) {
        self.0.store(true, Ordering::Relaxed);
    }

    fn check(&self) -> Result<()> {
        if self.0.load(Ordering::Relaxed) {
            return Err(error("Rhythm review cancelled"));
        }
        Ok(())
    }
}

// The native controller borrows both objects from a worker thread.
const _: fn() = || {
    fn require_sync<T: Sync>() {}
    require_sync::<LibrarySession>();
    require_sync::<RhythmCueCancel>();
};

fn error(message: impl std::fmt::Display) -> SessionError {
    SessionError {
        message: message.to_string(),
    }
}

pub(crate) fn command(
    session: &LibrarySession,
    home: &Path,
    preview: &Path,
    operation: &str,
    spec: &str,
    cancel: &RhythmCueCancel,
) -> Result<String> {
    if !session.independent || !home.is_absolute() {
        return Err(error("Rhythm cues require a private Wave project"));
    }
    if spec.len() > 65_536 {
        return Err(error("the Rhythm command is too large"));
    }
    let root = session
        .catalog_path()
        .parent()
        .ok_or_else(|| error("missing Wave project folder"))?
        .canonicalize()
        .map_err(error)?;
    let response = match operation {
        "create" => create(session, home, decode(spec)?)?,
        "publish" => publish(session, home, decode(spec)?)?,
        "list" => list(session, home, decode(spec)?)?,
        "launch" => launch(session, home, decode(spec)?)?,
        "review" => review(session, home, preview, decode(spec)?, cancel)?,
        "apply" => apply(session, &root, home, preview, decode(spec)?)?,
        "edit_grid" => edit_grid(session, decode(spec)?)?,
        _ => return Err(error("unknown Rhythm command")),
    };
    serde_json::to_string(&response).map_err(error)
}

fn decode<T: serde::de::DeserializeOwned>(input: &str) -> Result<T> {
    serde_json::from_str(input).map_err(error)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Task {
    request: Request,
    initial_revision: i64,
    request_json: Option<String>,
    adopted: Option<Receipt>,
    #[serde(default)]
    reviewed_history: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Receipt {
    manifest_hash: String,
    manifest: protocol::Manifest,
    revision_id: i64,
    start_ms: u64,
    stems: BTreeMap<String, StemPlacement>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
struct StemPlacement {
    track_id: AssemblyTrackId,
    clip_id: AssemblyClipId,
    asset_id: AssetId,
}

#[derive(Debug, Clone, Copy, Deserialize)]
struct Project {
    project_id: SoundAssemblyId,
    revision_id: i64,
}

#[derive(Deserialize)]
struct Create {
    #[serde(flatten)]
    project: Project,
    title: String,
    brief: String,
    start_ms: u64,
    end_ms: u64,
}

#[derive(Deserialize)]
struct TaskSpec {
    #[serde(flatten)]
    project: Project,
    request_id: Uuid,
    #[serde(default)]
    include_reference: bool,
}

#[derive(Deserialize)]
struct Selection {
    #[serde(flatten)]
    project: Project,
    request_id: Option<Uuid>,
    standalone_path: Option<PathBuf>,
    start_ms: Option<u64>,
}

#[derive(Deserialize)]
struct Adoption {
    selection: Selection,
    manifest_hash: String,
}

fn active(tx: &Transaction<'_>, project: Project) -> Result<SoundAssemblyRevision> {
    let exists: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM sound_assemblies WHERE id=?1 AND archived_at_millis IS NULL)",
        [project.project_id.to_string()],
        |row| row.get(0),
    ).map_err(error)?;
    if !exists {
        return Err(error("the Wave project is unavailable"));
    }
    let saved = echo_catalog::latest_sound_assembly(tx, project.project_id)?
        .ok_or_else(|| error("the Wave project has no saved revision"))?;
    if saved.revision_id != project.revision_id {
        return Err(error(
            "the Wave timeline changed; review from its current revision",
        ));
    }
    Ok(saved)
}

fn task_prefix(project: SoundAssemblyId) -> String {
    format!("{PREFIX}task/{project}/")
}

fn task_key(project: SoundAssemblyId, id: Uuid) -> String {
    format!("{}{id}", task_prefix(project))
}

fn read_meta<T: serde::de::DeserializeOwned>(tx: &Transaction<'_>, key: &str) -> Result<Option<T>> {
    let value: Option<String> = tx
        .query_row(
            "SELECT value FROM catalog_meta WHERE key=?1",
            [key],
            |row| row.get(0),
        )
        .optional()
        .map_err(error)?;
    value.as_deref().map(decode).transpose()
}

fn write_meta(tx: &Transaction<'_>, key: &str, value: &impl Serialize) -> Result<()> {
    let json = serde_json::to_string(value).map_err(error)?;
    tx.execute(
        "INSERT INTO catalog_meta(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![key, json],
    ).map_err(error)?;
    Ok(())
}

fn task(tx: &Transaction<'_>, project: SoundAssemblyId, id: Uuid) -> Result<Task> {
    let task: Task = read_meta(tx, &task_key(project, id))?
        .ok_or_else(|| error("this Rhythm request does not belong to the project"))?;
    if task.request.request_id != id || task.request.schema != protocol::REQUEST_SCHEMA {
        return Err(error("stored Rhythm request identity changed"));
    }
    Ok(task)
}

fn make_private_directory(directory: &Path) -> Result<()> {
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    match builder.create(directory) {
        Ok(()) => Ok(()),
        Err(failure) if failure.kind() == std::io::ErrorKind::AlreadyExists => {
            protocol::require_directory(directory)
        }
        Err(failure) => Err(error(failure)),
    }
}

fn create(session: &LibrarySession, home: &Path, spec: Create) -> Result<Value> {
    if !protocol::valid_text(&spec.title, 256)
        || !protocol::valid_text(&spec.brief, 4000)
        || spec.end_ms <= spec.start_ms
    {
        return Err(error("enter a Rhythm brief and a nonempty target range"));
    }
    session.catalog.with_transaction(|tx| {
        let saved = active(tx, spec.project)?;
        if spec.end_ms > saved.assembly.duration_millis() {
            return Err(error(
                "the Rhythm cue range extends beyond the Wave timeline",
            ));
        }
        let id = Uuid::new_v4();
        make_private_directory(home)?;
        let folder = home.join(id.to_string());
        if folder.exists() {
            return Err(error("the Rhythm task already exists"));
        }
        make_private_directory(&folder)?;
        let task = Task {
            request: Request {
                schema: protocol::REQUEST_SCHEMA.into(),
                request_id: id,
                title: spec.title,
                brief: spec.brief,
                start_ms: spec.start_ms,
                end_ms: spec.end_ms,
                reference: None,
            },
            initial_revision: saved.revision_id,
            request_json: None,
            adopted: None,
            reviewed_history: Vec::new(),
        };
        write_meta(tx, &task_key(spec.project.project_id, id), &task)?;
        Ok(json!({
            "request": task.request, "reference_path": folder.join(protocol::REFERENCE)
        }))
    })
}

fn publish(session: &LibrarySession, home: &Path, spec: TaskSpec) -> Result<Value> {
    session.catalog.with_transaction(|tx| {
        let saved = active(tx, spec.project)?;
        let mut task = task(tx, spec.project.project_id, spec.request_id)?;
        if task.initial_revision != saved.revision_id || task.request_json.is_some() {
            return Err(error("the Rhythm request is stale or already published"));
        }
        let folder = home.join(spec.request_id.to_string());
        protocol::require_directory(&folder)?;
        if spec.include_reference {
            task.request.reference =
                Some(protocol::Reference::read(&folder, task.request.frames())?);
        }
        let raw = serde_json::to_string(&task.request).map_err(error)?;
        let path = folder.join(protocol::REQUEST);
        let mut staged = tempfile::NamedTempFile::new_in(&folder).map_err(error)?;
        staged.write_all(raw.as_bytes()).map_err(error)?;
        staged.as_file().sync_all().map_err(error)?;
        staged.persist_noclobber(&path).map_err(error)?;
        task.request_json = Some(raw);
        write_meta(
            tx,
            &task_key(spec.project.project_id, spec.request_id),
            &task,
        )?;
        Ok(json!({"request_path": path}))
    })
}

fn check_request(task: &Task, folder: &Path) -> Result<String> {
    protocol::require_directory(folder)?;
    let raw = task
        .request_json
        .as_ref()
        .ok_or_else(|| error("the Rhythm request is still a draft"))?;
    let hash = protocol::sha(raw.as_bytes());
    if protocol::sha_file(&folder.join(protocol::REQUEST), 65_536)? != hash {
        return Err(error("the original Rhythm request has changed"));
    }
    Ok(hash)
}

fn request_alignment(
    tx: &Transaction<'_>,
    saved: &SoundAssemblyRevision,
    task: &Task,
) -> Result<bool> {
    if task.adopted.is_some() || saved.revision_id == task.initial_revision {
        return Ok(true);
    }
    let start = task.request.start_ms;
    let end = task.request.end_ms;
    if task.request_json.is_none() || end > saved.assembly.duration_millis() {
        return Ok(false);
    }
    let Some(initial) =
        echo_catalog::sound_assembly_at_revision(tx, saved.assembly.id(), task.initial_revision)?
    else {
        return Ok(false);
    };
    // A published cue has an absolute time range. Compare the source placement
    // in that range so fader, routing and other mix edits can be auditioned
    // against the cue on the current revision.
    let placements = |document: &SoundAssembly| {
        document
            .tracks()
            .iter()
            .flat_map(|track| {
                track
                    .clips()
                    .iter()
                    .filter(move |clip| {
                        clip.timeline_start_millis() < end && clip.timeline_end_millis() > start
                    })
                    .map(move |clip| {
                        (
                            track.id(),
                            clip.id(),
                            clip.asset_id(),
                            clip.adjustment_revision_id(),
                            clip.timeline_start_millis(),
                            clip.source_start_millis(),
                            clip.source_end_millis(),
                        )
                    })
            })
            .collect::<BTreeSet<_>>()
    };
    Ok(placements(&initial.assembly) == placements(&saved.assembly))
}

fn list(session: &LibrarySession, home: &Path, project: Project) -> Result<Value> {
    session.catalog.with_transaction(|tx| {
        let saved = active(tx, project)?;
        let mut query = tx
            .prepare("SELECT value FROM catalog_meta WHERE key GLOB ?1 ORDER BY rowid DESC")
            .map_err(error)?;
        let tasks = query
            .query_map([format!("{}*", task_prefix(project.project_id))], |row| {
                row.get::<_, String>(0)
            })
            .map_err(error)?;
        let mut entries = Vec::new();
        for row in tasks {
            let task: Task = decode(&row.map_err(error)?)?;
            let folder = home.join(task.request.request_id.to_string());
            let aligned = request_alignment(tx, &saved, &task)?;
            let available = protocol::require_directory(&folder).is_ok();
            let (status, latest_hash) = if !aligned {
                ("stale", None)
            } else if !available {
                (if task.adopted.is_some() { "applied" } else { "unavailable" }, None)
            } else if task.request_json.is_none() {
                ("draft", None)
            } else {
                match protocol::latest_identity(&folder) {
                    Ok(Some(hash)) if task.reviewed_history.contains(&hash) => ("applied", Some(hash)),
                    Ok(Some(hash)) => ("return_available", Some(hash)),
                    Ok(None) if task.adopted.is_some() => ("applied", None),
                    Ok(None) => ("waiting", None),
                    Err(_) => ("return_unavailable", None),
                }
            };
            entries.push(json!({
                "request":task.request, "status":status, "latest_hash":latest_hash,
                "can_open":aligned && available,
                "mix_changed":task.adopted.is_none() && saved.revision_id != task.initial_revision && aligned
            }));
        }
        Ok(json!({"tasks":entries}))
    })
}

fn launch(session: &LibrarySession, home: &Path, spec: TaskSpec) -> Result<Value> {
    session.catalog.with_transaction(|tx| {
        let saved = active(tx, spec.project)?;
        let task = task(tx, spec.project.project_id, spec.request_id)?;
        if !request_alignment(tx, &saved, &task)? {
            return Err(error(
                "audio placement changed in the Rhythm range; create a new request",
            ));
        }
        let folder = home.join(spec.request_id.to_string());
        check_request(&task, &folder)?;
        Ok(json!({"request_path":folder.join(protocol::REQUEST)}))
    })
}

struct Target {
    saved: SoundAssemblyRevision,
    task: Option<Task>,
    package: Package,
    start: u64,
}

fn target(tx: &Transaction<'_>, home: &Path, selection: &Selection) -> Result<Target> {
    let saved = active(tx, selection.project)?;
    let (task, package, start) = match (selection.request_id, &selection.standalone_path) {
        (Some(id), None) => {
            let task = task(tx, selection.project.project_id, id)?;
            if !request_alignment(tx, &saved, &task)? {
                return Err(error(
                    "audio placement changed in the Rhythm range; create a new request",
                ));
            }
            let folder = home.join(id.to_string());
            let hash = check_request(&task, &folder)?;
            let package = Package::load(&protocol::latest(&folder)?)?;
            if package.manifest.request_id != Some(id)
                || package.manifest.request_sha256.as_deref() != Some(&hash)
                || package.manifest.frames != task.request.frames()
            {
                return Err(error(
                    "the Rhythm take does not match this request and range",
                ));
            }
            if task.reviewed_history.contains(&package.identity) {
                return Err(error("this Rhythm take was already adopted"));
            }
            let start = task.request.start_ms;
            (Some(task), package, start)
        }
        (None, Some(path)) => {
            let package = Package::load(path)?;
            if package.manifest.request_id.is_some() {
                return Err(error(
                    "review this Rhythm take in its original Wave request",
                ));
            }
            let start = selection
                .start_ms
                .ok_or_else(|| error("choose a start time for the Rhythm stems"))?;
            if start > saved.assembly.duration_millis() {
                return Err(error("choose a start time within the Wave project"));
            }
            let key = standalone_key(selection.project.project_id, &package.identity);
            if read_meta::<Receipt>(tx, &key)?.is_some() {
                return Err(error(
                    "this Rhythm export was already adopted in the project",
                ));
            }
            (None, package, start)
        }
        _ => return Err(error("choose one Rhythm request or export")),
    };
    Ok(Target {
        saved,
        task,
        package,
        start,
    })
}

fn standalone_key(project: SoundAssemblyId, hash: &str) -> String {
    format!("{PREFIX}standalone/{project}/{hash}")
}

#[derive(Debug, Clone, Copy, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct MusicGrid {
    pub first_bar: u32,
    pub bar_count: u32,
    pub tempo_bpm: u32,
    pub meter_numerator: u16,
    pub meter_denominator: u16,
}

impl MusicGrid {
    pub(crate) fn end_bar(self) -> Option<u32> {
        self.first_bar.checked_add(self.bar_count)
    }

    pub(crate) fn boundary(self, bar: u32) -> Option<u64> {
        let offset = bar.checked_sub(self.first_bar)?;
        if self.first_bar == 0 || self.bar_count == 0 || offset > self.bar_count {
            return None;
        }
        let numerator = u64::from(self.meter_numerator) * 240_000;
        let divisor = u64::from(self.meter_denominator) * u64::from(self.tempo_bpm);
        if divisor == 0 || numerator < divisor {
            return None;
        }
        // Match Rhythm's rounding from the score origin, without accumulating
        // errors from rounding the duration of each bar separately.
        let time = numerator
            .checked_mul(u64::from(offset))?
            .checked_add(divisor / 2)?
            / divisor;
        (time <= echo_domain::MAX_ASSEMBLY_DURATION_MILLIS).then_some(time)
    }
}

fn aligned_music_grid(receipt: &Receipt, assembly: &SoundAssembly) -> Option<MusicGrid> {
    let duration = receipt.manifest.frames / 48;
    if receipt.start_ms != 0
        || receipt.stems.is_empty()
        || assembly.clip_count() != receipt.stems.len()
    {
        return None;
    }
    for stem in receipt.stems.values() {
        let track = assembly
            .tracks()
            .iter()
            .find(|track| track.id() == stem.track_id)?;
        let [clip] = track.clips() else {
            return None;
        };
        if clip.id() != stem.clip_id
            || clip.asset_id() != stem.asset_id
            || clip.adjustment_revision_id() != 0
            || clip.timeline_start_millis() != 0
            || clip.source_start_millis() != 0
            || clip.source_end_millis() != duration
        {
            return None;
        }
    }
    let source = &receipt.manifest.source;
    let tempo_bpm = source.tempo_bpm as u32;
    if f64::from(tempo_bpm) != source.tempo_bpm {
        return None;
    }
    let grid = MusicGrid {
        first_bar: source.first_bar.checked_add(1)?,
        bar_count: source.bar_count,
        tempo_bpm,
        meter_numerator: source.meter_numerator,
        meter_denominator: source.meter_denominator,
    };
    (grid.boundary(grid.end_bar()?) == Some(duration)).then_some(grid)
}

fn edit_grid(session: &LibrarySession, project: Project) -> Result<Value> {
    session.catalog.with_transaction(|tx| {
        let task_prefix = task_prefix(project.project_id);
        let mut query = tx
            .prepare("SELECT key,value FROM catalog_meta WHERE key GLOB ?1 OR key GLOB ?2")
            .map_err(error)?;
        let rows = query
            .query_map(
                [
                    format!("{task_prefix}*"),
                    standalone_key(project.project_id, "*"),
                ],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)),
            )
            .map_err(error)?;
        let mut saved = None;
        for row in rows {
            let (key, value) = row.map_err(error)?;
            let receipt = if key.starts_with(&task_prefix) {
                decode::<Task>(&value)?.adopted
            } else {
                Some(decode(&value)?)
            };
            if let Some(receipt) = receipt {
                if saved.is_none() {
                    saved = Some(active(tx, project)?.assembly);
                }
                if let Some(grid) = saved
                    .as_ref()
                    .and_then(|document| aligned_music_grid(&receipt, document))
                {
                    return Ok(json!({"grid": grid}));
                }
            }
        }
        Ok(json!({"grid": null}))
    })
}

fn cue_document(
    target: &Target,
    assets: &[AssetId],
) -> Result<(SoundAssembly, BTreeMap<String, StemPlacement>)> {
    let duration = target.package.manifest.frames / 48;
    let prior = target.task.as_ref().and_then(|task| task.adopted.as_ref());
    let mut document = serde_json::to_value(&target.saved.assembly).map_err(error)?;
    let tracks = document["tracks"]
        .as_array_mut()
        .ok_or_else(|| error("invalid Wave audio tracks"))?;
    let stems = &target.package.manifest.tracks;
    let any_solo = target
        .saved
        .assembly
        .tracks()
        .iter()
        .any(AssemblyTrack::solo);
    if let Some(prior) = prior {
        if stems.len() != prior.stems.len()
            || prior.manifest.frames != target.package.manifest.frames
            || prior.start_ms != target.start
        {
            return Err(error(
                "the new Rhythm arrangement needs a separate Wave placement",
            ));
        }
    } else if tracks.len() + stems.len() > echo_domain::MAX_ASSEMBLY_TRACKS
        || target.saved.assembly.clip_count() + stems.len() > echo_domain::MAX_ASSEMBLY_CLIPS
    {
        return Err(error(
            "the Rhythm stems exceed the remaining Wave track or clip capacity",
        ));
    }
    let mut placements = BTreeMap::new();
    for (stem, &asset_id) in stems.iter().zip(assets) {
        let placement = if let Some(prior) = prior {
            let old = prior
                .stems
                .get(&stem.id)
                .ok_or_else(|| error("Rhythm changed its tracks; use a separate Wave placement"))?;
            let track = tracks
                .iter_mut()
                .find(|track| track["id"].as_str() == Some(&old.track_id.to_string()))
                .ok_or_else(|| error("a Rhythm track was removed from the Wave timeline"))?;
            let clips = track["clips"]
                .as_array_mut()
                .ok_or_else(|| error("a Rhythm track no longer has Wave clips"))?;
            let original = old.asset_id.to_string();
            if clips
                .iter()
                .filter(|clip| clip["assetId"].as_str() == Some(&original))
                .count()
                > 1
            {
                return Err(error(
                    "a Rhythm clip was split or copied on its track; use a separate placement",
                ));
            }
            let clip = clips
                .iter_mut()
                .find(|clip| clip["id"].as_str() == Some(&old.clip_id.to_string()))
                .ok_or_else(|| error("a Rhythm clip was removed from the Wave timeline"))?;
            if clip["assetId"].as_str() != Some(&original)
                || clip["adjustmentRevisionId"].as_i64() != Some(0)
                || clip["sourceEndMillis"]
                    .as_u64()
                    .is_none_or(|end| end > duration)
            {
                return Err(error(
                    "a Rhythm clip's source changed in Wave; use a separate placement",
                ));
            }
            clip["assetId"] = json!(asset_id);
            StemPlacement { asset_id, ..*old }
        } else {
            let clip_id = AssemblyClipId::new();
            let track_id = AssemblyTrackId::new();
            let clip = AssemblyClip::new(
                clip_id,
                asset_id,
                0,
                0,
                duration,
                target.start,
                0,
                0,
                0,
                0,
                FadeCurve::Linear,
                FadeCurve::Linear,
                false,
            )
            .map_err(error)?
            .with_source_role(AssemblySourceRole::Material);
            let track = AssemblyTrack::new(
                track_id,
                stem.name.clone(),
                0,
                0,
                false,
                any_solo,
                vec![clip],
            )
            .map_err(error)?;
            tracks.push(serde_json::to_value(track).map_err(error)?);
            StemPlacement {
                track_id,
                clip_id,
                asset_id,
            }
        };
        placements.insert(stem.id.clone(), placement);
    }
    let document: SoundAssembly = serde_json::from_value(document).map_err(error)?;
    document.validate().map_err(error)?;
    Ok((document, placements))
}

fn review(
    session: &LibrarySession,
    home: &Path,
    preview: &Path,
    selection: Selection,
    cancel: &RhythmCueCancel,
) -> Result<Value> {
    cancel.check()?;
    let target = session
        .catalog
        .with_transaction(|tx| target(tx, home, &selection))?;
    let assets: Vec<_> = target
        .package
        .manifest
        .tracks
        .iter()
        .map(|_| AssetId::new())
        .collect();
    let (document, placements) = cue_document(&target, &assets)?;
    let paths = target.package.preview(preview, cancel)?;
    cancel.check()?;
    let clip_ids: BTreeSet<_> = placements
        .values()
        .map(|placement| placement.clip_id)
        .collect();
    // A version swap follows the actual clips in Wave, including any trims or
    // placement moves. The Rhythm request still identifies the original score window.
    let (start, end) = document
        .tracks()
        .iter()
        .flat_map(AssemblyTrack::clips)
        .filter(|clip| clip_ids.contains(&clip.id()))
        .fold((u64::MAX, 0), |(start, end), clip| {
            (
                start.min(clip.timeline_start_millis()),
                end.max(clip.timeline_end_millis()),
            )
        });
    let duration = target.package.manifest.frames / 48;
    let sources: Vec<_> = target
        .package
        .manifest
        .tracks
        .iter()
        .zip(paths)
        .map(|(stem, path)| {
            let placement = placements[&stem.id];
            json!({
                "clipId": placement.clip_id, "assetId": placement.asset_id,
                "path": path, "unadjustedPreviewMillis": duration
            })
        })
        .collect();
    Ok(json!({
        "manifest":target.package.manifest,"manifest_hash":target.package.identity,
        "start_ms":start,"end_ms":end,
        "replaces_cue":target.task.as_ref().is_some_and(|task| task.adopted.is_some()),
        "document":document,"sources":sources
    }))
}

fn apply(
    session: &LibrarySession,
    root: &Path,
    home: &Path,
    preview: &Path,
    spec: Adoption,
) -> Result<Value> {
    let target = session
        .catalog
        .with_transaction(|tx| target(tx, home, &spec.selection))?;
    if target.package.identity != spec.manifest_hash {
        return Err(error(
            "Rhythm returned a different take; audition it before adopting",
        ));
    }
    // Prepare and verify the exact auditioned audio before holding a Catalog
    // write transaction. No project asset is published until the target is checked again.
    protocol::require_directory(preview)?;
    let frames = target.package.manifest.frames;
    let mut prepared = target
        .package
        .manifest
        .tracks
        .iter()
        .map(|stem| prepare_stem(session, root, preview, stem, frames))
        .collect::<Result<Vec<_>>>()?;
    let mut created = Vec::new();
    let result = session.catalog.with_transaction(|tx| {
        // Recheck the authoritative target and current published take before mutation.
        let current = self::target(tx, home, &spec.selection)?;
        if current.package.identity != spec.manifest_hash {
            return Err(error(
                "Rhythm returned a different take; audition it before adopting",
            ));
        }
        let mut assets = Vec::new();
        let duration = current.package.manifest.frames / 48;
        let mut admitted = HashMap::new();
        for (stem, source) in current.package.manifest.tracks.iter().zip(&mut prepared) {
            let id = if let Some(&id) = admitted.get(&source.hash) {
                id
            } else {
                let id = admit(tx, root, stem, source, duration, &mut created)?;
                admitted.insert(source.hash, id);
                id
            };
            echo_catalog::attach_project_material(
                tx,
                &spec.selection.project.project_id.to_string(),
                &id.to_string(),
            )?;
            assets.push(id);
        }
        let (document, stems) = cue_document(&current, &assets)?;
        let saved = echo_catalog::record_sound_assembly(tx, &document, now_millis())?;
        let receipt = Receipt {
            manifest_hash: current.package.identity,
            manifest: current.package.manifest,
            revision_id: saved.revision_id,
            start_ms: current.start,
            stems,
        };
        let project = spec.selection.project.project_id;
        if let Some(mut task) = current.task {
            let id = task.request.request_id;
            task.reviewed_history.push(receipt.manifest_hash.clone());
            task.adopted = Some(receipt.clone());
            write_meta(tx, &task_key(project, id), &task)?;
        } else {
            write_meta(
                tx,
                &standalone_key(project, &receipt.manifest_hash),
                &receipt,
            )?;
        }
        Ok(json!({"project_id":project,"revision_id":saved.revision_id,"receipt":receipt}))
    });
    if result.is_err() {
        for path in created {
            let _ = fs::remove_file(path);
        }
    }
    result
}

struct PreparedStem {
    hash: ContentHash,
    size_bytes: u64,
    relative: PathBuf,
    existing_asset: Option<AssetId>,
    existing_modified: Option<std::time::SystemTime>,
    staging: Option<tempfile::NamedTempFile>,
}

fn prepare_stem(
    session: &LibrarySession,
    root: &Path,
    preview: &Path,
    stem: &protocol::Stem,
    frames: u64,
) -> Result<PreparedStem> {
    let max = protocol::max_wave_bytes(frames);
    let snapshot = protocol::audition_path(preview, stem);
    let mut staging = tempfile::NamedTempFile::new_in(root).map_err(error)?;
    let mut content = blake3::Hasher::new();
    let sha = protocol::copy_sha(
        protocol::regular_file(&snapshot, max)?,
        &mut staging,
        max,
        None,
        Some(&mut content),
    )?;
    if sha != stem.sha256 {
        return Err(error("an auditioned Rhythm stem changed"));
    }
    let hash = ContentHash::from(content.finalize());
    let size_bytes = staging.as_file().metadata().map_err(error)?.len();
    let existing = session.catalog.with_transaction(|tx| -> Result<_> {
        Ok(echo_catalog::find_by_content_hash(tx, hash)?)
    })?;
    if let AssetLookup::Found(asset) = existing {
        let original = root
            .join(&asset.original.path)
            .canonicalize()
            .map_err(error)?;
        if !original.starts_with(root)
            || asset.original.duration_millis != Some(frames / 48)
            || echo_core::hash_file(&original).map_err(error)? != hash
        {
            return Err(error(
                "an existing Wave source conflicts with a Rhythm stem",
            ));
        }
        let modified = fs::metadata(&original)
            .and_then(|meta| meta.modified())
            .map_err(error)?;
        return Ok(PreparedStem {
            hash,
            size_bytes,
            relative: asset.original.path.clone(),
            existing_asset: Some(asset.id),
            existing_modified: Some(modified),
            staging: None,
        });
    }
    let media = root.join("media");
    make_private_directory(&media)?;
    let folder = media.join(hash.to_string());
    make_private_directory(&folder)?;
    let path = folder.join("rhythm-stem.wav");
    let relative = path.strip_prefix(root).map_err(error)?.to_owned();
    let (staging, existing_modified) = if path.exists() {
        if protocol::sha_file(&path, max)? != stem.sha256 {
            return Err(error("stored Wave media conflicts with a Rhythm stem"));
        }
        (
            None,
            Some(
                fs::metadata(&path)
                    .and_then(|meta| meta.modified())
                    .map_err(error)?,
            ),
        )
    } else {
        staging.as_file().sync_all().map_err(error)?;
        (Some(staging), None)
    };
    Ok(PreparedStem {
        hash,
        size_bytes,
        relative,
        existing_asset: None,
        existing_modified,
        staging,
    })
}

fn admit(
    tx: &Transaction<'_>,
    root: &Path,
    stem: &protocol::Stem,
    source: &mut PreparedStem,
    duration: u64,
    created: &mut Vec<PathBuf>,
) -> Result<AssetId> {
    let path = root.join(&source.relative);
    if let Some(modified) = source.existing_modified {
        let meta = fs::symlink_metadata(&path).map_err(error)?;
        if !meta.file_type().is_file()
            || meta.len() != source.size_bytes
            || meta.modified().map_err(error)? != modified
        {
            return Err(error(
                "stored Wave media changed while adopting the Rhythm stems",
            ));
        }
    }
    match (
        source.existing_asset,
        echo_catalog::find_by_content_hash(tx, source.hash)?,
    ) {
        (Some(expected), AssetLookup::Found(asset))
            if asset.id == expected
                && asset.original.path == source.relative
                && asset.original.duration_millis == Some(duration) =>
        {
            return Ok(asset.id);
        }
        (None, AssetLookup::NotFound) => {}
        _ => return Err(error("Wave's source catalog changed during stem adoption")),
    }
    if let Some(staging) = source.staging.take() {
        staging.persist_noclobber(&path).map_err(error)?;
        created.push(path);
    }
    let asset = match echo_catalog::register_asset(
        tx,
        &AssetRegistrationInput {
            content_hash: source.hash,
            path: &source.relative,
            size_bytes: source.size_bytes,
            codec: Some("pcm_s16le"),
            duration_millis: Some(duration),
            recorded_at_millis: None,
            imported_at_millis: now_millis(),
        },
    )? {
        RegisterAsset::Created(asset) => asset,
        RegisterAsset::Existed(_) => {
            return Err(error("Wave's source catalog changed during stem adoption"));
        }
    };
    echo_catalog::set_sound_membership(tx, &asset.id.to_string(), false, false, "music")?;
    echo_catalog::record_source_metadata(
        tx,
        asset.id,
        &echo_catalog::SourceMetadata {
            container_format: "wav".into(),
            sample_rate: protocol::RATE,
            channel_count: u32::from(protocol::CHANNELS),
            entries: vec![echo_catalog::SourceMetadataEntry {
                key: "title".into(),
                value: stem.name.clone(),
            }],
        },
        None,
    )?;
    Ok(asset.id)
}

#[cfg(test)]
mod tests;
