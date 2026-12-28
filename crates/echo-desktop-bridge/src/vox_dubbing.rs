//! Wave's file-only Vox handoff. The private Catalog stores the request bytes,
//! target fingerprint and adopted receipt; no Vox or Echo Library DB is opened.
mod protocol;
pub(crate) mod reference;
mod store;

use crate::session::{LibrarySession, SessionError, now_millis};
use echo_catalog::{AssetLookup, AssetRegistrationInput, RegisterAsset, SoundAssemblyRevision};
use echo_domain::{
    AssemblyClip, AssemblyClipId, AssemblyMaster, AssemblySourceRole, AssemblyTrack,
    AssemblyTrackId, AssetId, ContentHash, DubbingMode, DubbingPlacement, FadeCurve, SoundAssembly,
    SoundAssemblyId, dub_assembly,
};
use protocol::{Candidate, Request, Target};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use uuid::Uuid;

pub(crate) const REQUEST_SCHEMA: &str = protocol::REQUEST_SCHEMA;
pub(crate) const RESULT_SCHEMA: &str = protocol::RESULT_SCHEMA;
const KEY_PREFIX: &str = "wave_vox_dubbing_v1/request/";
const STANDALONE_PREFIX: &str = "wave_vox_dubbing_v1/standalone/";

type Result<T> = std::result::Result<T, SessionError>;
fn error(message: impl std::fmt::Display) -> SessionError {
    SessionError {
        message: message.to_string(),
    }
}
fn checked<T>(value: std::result::Result<T, String>) -> Result<T> {
    value.map_err(error)
}
fn decode<T: serde::de::DeserializeOwned>(input: &str) -> Result<T> {
    if input.len() > protocol::MAX_RESULT_BYTES as usize {
        return Err(error("Vox command is too large"));
    }
    serde_json::from_str(input).map_err(error)
}
fn encode(value: &impl Serialize) -> Result<String> {
    serde_json::to_string(value).map_err(error)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Placement {
    project_id: SoundAssemblyId,
    revision_id: i64,
    mode: DubbingMode,
    track_id: AssemblyTrackId,
    clip_id: Option<AssemblyClipId>,
    start_ms: u64,
    end_ms: u64,
}
impl Placement {
    fn domain(self) -> DubbingPlacement {
        DubbingPlacement {
            track_id: self.track_id,
            clip_id: self.clip_id,
            start_ms: self.start_ms,
            end_ms: self.end_ms,
        }
    }
    fn validate(self, tx: &Transaction<'_>) -> Result<SoundAssemblyRevision> {
        let revision = active_revision(tx, self.project_id)?;
        if revision.revision_id != self.revision_id {
            return Err(error(
                "the project has changed; create a new dubbing request",
            ));
        }
        checked(self.domain().validate(&revision.assembly, self.mode))?;
        Ok(revision)
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct CreateSpec {
    placement: Placement,
    text: String,
    context: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum State {
    Pending,
    Cancelled,
    Applied,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Task {
    request_json: String,
    request_hash: String,
    state: State,
    receipt: Option<Receipt>,
}
impl Task {
    fn request(&self) -> Result<Request> {
        if protocol::digest(self.request_json.as_bytes()) != self.request_hash {
            return Err(error("stored Vox request identity does not match"));
        }
        decode(&self.request_json)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Receipt {
    request_id: Uuid,
    result_manifest_hash: String,
    manifest: protocol::ResultManifest,
    project_id: SoundAssemblyId,
    revision_id: i64,
    asset_id: AssetId,
    clip_id: AssemblyClipId,
}

fn private_project(session: &LibrarySession) -> Result<PathBuf> {
    if !session.independent {
        return Err(error("Vox dubbing requires a private editing project"));
    }
    let path = session
        .catalog_path()
        .parent()
        .ok_or_else(|| error("missing private project root"))?;
    path.canonicalize().map_err(error)
}
fn sql<T>(result: rusqlite::Result<T>) -> Result<T> {
    result.map_err(error)
}
fn fingerprint(revision: &SoundAssemblyRevision) -> Result<String> {
    Ok(format!(
        "{}:{}",
        revision.revision_id,
        protocol::digest(encode(&revision.assembly)?.as_bytes())
    ))
}
fn active_revision(tx: &Transaction<'_>, id: SoundAssemblyId) -> Result<SoundAssemblyRevision> {
    let active: bool = sql(tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM sound_assemblies WHERE id=?1 AND archived_at_millis IS NULL)",
        [id.to_string()],
        |row| row.get(0),
    ))?;
    if !active {
        return Err(error("dubbing project is unavailable or archived"));
    }
    echo_catalog::latest_sound_assembly(tx, id)?
        .ok_or_else(|| error("dubbing project has no saved revision"))
}
fn check_target(tx: &Transaction<'_>, request: &Request) -> Result<SoundAssemblyRevision> {
    let saved = active_revision(tx, request.target.project_id)?;
    if fingerprint(&saved)? != request.target.revision {
        return Err(error(
            "the project has changed since requesting this voice; start a new request",
        ));
    }
    checked(
        request
            .target
            .placement()
            .validate(&saved.assembly, request.mode),
    )?;
    Ok(saved)
}
fn key(id: Uuid) -> String {
    format!("{KEY_PREFIX}{id}")
}
fn read_meta<T: serde::de::DeserializeOwned>(tx: &Transaction<'_>, key: &str) -> Result<Option<T>> {
    let raw: Option<String> = sql(tx
        .query_row("SELECT value FROM catalog_meta WHERE key=?1", [key], |r| {
            r.get(0)
        })
        .optional())?;
    raw.as_deref()
        .map(|value| serde_json::from_str(value).map_err(error))
        .transpose()
}
fn write_meta(tx: &Transaction<'_>, key: &str, value: &impl Serialize) -> Result<()> {
    sql(tx.execute("INSERT INTO catalog_meta(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![key,encode(value)?]))?;
    Ok(())
}
fn read_task(tx: &Transaction<'_>, id: Uuid) -> Result<(Task, Request)> {
    let task: Task = read_meta(tx, &key(id))?
        .ok_or_else(|| error("this request does not belong to the current project"))?;
    let request = task.request()?;
    if request.request_id != id || request.schema != REQUEST_SCHEMA {
        return Err(error("stored Vox request does not match its identity"));
    }
    Ok((task, request))
}
fn pending(task: &Task) -> Result<()> {
    match task.state {
        State::Pending => Ok(()),
        State::Cancelled => Err(error("Vox request was cancelled")),
        State::Applied => Err(error("Vox result was already adopted")),
    }
}
fn truncate_utf8(value: &str, bytes: usize) -> String {
    value
        .chars()
        .take_while({
            let mut length = 0;
            move |c| {
                length += c.len_utf8();
                length <= bytes
            }
        })
        .collect()
}

pub(crate) fn create(session: &LibrarySession, home: &Path, input: &str) -> Result<String> {
    private_project(session)?;
    let spec: CreateSpec = decode(input)?;
    if !protocol::valid_text(&spec.text, 64 * 1024)
        || !protocol::valid_text(&spec.context, 32 * 1024)
    {
        return Err(error("Vox text or context is too long or invalid"));
    }
    session.catalog.with_transaction(|tx| {
        let saved=spec.placement.validate(tx)?;
        let count:i64=sql(tx.query_row("SELECT count(*) FROM catalog_meta WHERE key GLOB 'wave_vox_dubbing_v1/request/*'",[],|r|r.get(0)))?;
        if count>=512 { return Err(error("this project has reached the saved Vox request limit")); }
        let request=Request {
            schema:REQUEST_SCHEMA.into(),request_id:Uuid::new_v4(),mode:spec.placement.mode,
            target:Target { project_id:saved.assembly.id(),revision:fingerprint(&saved)?,
                track_id:spec.placement.track_id,clip_id:spec.placement.clip_id,start_ms:spec.placement.start_ms,end_ms:spec.placement.end_ms },
            project_title:Some(truncate_utf8(saved.assembly.name(),256)),
            text:Some(spec.text),context:Some(spec.context),
        };
        let raw=encode(&request)?;
        let task=Task {request_hash:protocol::digest(raw.as_bytes()),request_json:raw,state:State::Pending,receipt:None};
        if task.request_json.len()>protocol::MAX_REQUEST_BYTES as usize { return Err(error("Vox request is too large")); }
        let path=checked(store::create_task(home,&request,task.request_json.as_bytes()))?;
        write_meta(tx,&key(request.request_id),&task)?;
        encode(&json!({"request":request,"request_path":path,"request_hash":task.request_hash,"status":"waiting"}))
    })
}

pub(crate) fn list(session: &LibrarySession, home: &Path, project: &str) -> Result<String> {
    private_project(session)?;
    let project: SoundAssemblyId = project.parse().map_err(error)?;
    session.catalog.with_transaction(|tx|{
        let saved=active_revision(tx,project)?;
        let current=fingerprint(&saved)?;
        let mut stmt=sql(tx.prepare("SELECT value FROM catalog_meta WHERE key GLOB 'wave_vox_dubbing_v1/request/*' ORDER BY rowid DESC LIMIT 512"))?;
        let rows=sql(stmt.query_map([],|r|r.get::<_,String>(0)))?;
        let mut tasks=Vec::new();
        for raw in rows {
            let task:Task=serde_json::from_str(&sql(raw)?).map_err(error)?;
            let request=task.request()?;
            if request.target.project_id!=project { continue; }
            let dir=store::task_dir(home,request.request_id);
            let status=match task.state {
                State::Applied=>"applied", State::Cancelled=>"cancelled",
                State::Pending=>{
                    if checked(store::exists(&dir.join("cancelled.json")))? {"cancelled"}
                    else if checked(store::exists(&store::fence(&dir)))? { "consumed" }
                    else if request.target.revision!=current {"stale"}
                    else if store::check_request_file(home,request.request_id,task.request_json.as_bytes()).is_err() {"unavailable"}
                    else if checked(store::exists(&dir.join("result.json")))? {"returned"}
                    else {"waiting"}
                }
            };
            tasks.push(json!({"request":request,"request_path":dir.join("request.json"),"status":status}));
        }
        encode(&tasks)
    })
}

pub(crate) fn request_path(
    session: &LibrarySession,
    home: &Path,
    request_id: &str,
) -> Result<String> {
    private_project(session)?;
    let id = Uuid::parse_str(request_id).map_err(error)?;
    session.catalog.with_transaction(|tx| {
        let (task, request) = read_task(tx, id)?;
        pending(&task)?;
        check_target(tx, &request)?;
        let dir = checked(store::check_request_file(
            home,
            id,
            task.request_json.as_bytes(),
        ))?;
        checked(store::ensure_unconsumed(&dir))?;
        if checked(store::exists(&dir.join("result.json")))? {
            return Err(error(
                "Vox has already returned a candidate; review it or create a new request",
            ));
        }
        Ok(dir.join("request.json").to_string_lossy().into_owned())
    })
}

pub(crate) fn cancel(session: &LibrarySession, home: &Path, request_id: &str) -> Result<()> {
    private_project(session)?;
    let id = Uuid::parse_str(request_id).map_err(error)?;
    // Serialize cancellation, adoption and copies of the same saved project.
    let dir = store::task_dir(home, id);
    // Verify ownership before creating any directory/lock.
    session.catalog.with_transaction(|tx| {
        let (task, _) = read_task(tx, id)?;
        if task.state == State::Applied {
            return Err(error("Vox result was already adopted"));
        }
        Ok(())
    })?;
    let _guard = checked(store::lock(&dir))?;
    session.catalog.with_transaction(|tx|{
        let (mut task,request)=read_task(tx,id)?;
        if task.state==State::Cancelled { return Ok(()); }
        pending(&task)?;
        if checked(store::exists(&store::fence(&dir)))? { return Err(error("Vox result has already been adopted")); }
        let marker=dir.join("cancelled.json");
        let value=json!({"schema":protocol::CANCEL_SCHEMA,"request_id":request.request_id,"request_blake3":task.request_hash});
        if checked(store::exists(&marker))? {
            let raw=checked(protocol::read_bounded(&marker,4096))?;
            let actual:Value=serde_json::from_slice(&raw).map_err(error)?;
            if actual!=value { return Err(error("Vox cancellation identity does not match")); }
        } else {
            checked(store::publish_json(&marker,&value))?;
        }
        task.state=State::Cancelled;
        write_meta(tx,&key(id),&task)
    })
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Selection {
    request_id: Option<Uuid>,
    standalone_path: Option<PathBuf>,
}
fn load_selected(
    session: &LibrarySession,
    home: &Path,
    selection: &Selection,
) -> Result<(Candidate, Option<(Task, Request)>)> {
    match (&selection.request_id, &selection.standalone_path) {
        (Some(id), None) => {
            let (task, request) = session.catalog.with_transaction(|tx| {
                let (task, request) = read_task(tx, *id)?;
                pending(&task)?;
                check_target(tx, &request)?;
                Ok::<_, SessionError>((task, request))
            })?;
            let dir = checked(store::check_request_file(
                home,
                *id,
                task.request_json.as_bytes(),
            ))?;
            checked(store::ensure_unconsumed(&dir))?;
            let candidate = checked(protocol::load_candidate(&dir.join("result.json")))?;
            checked(candidate.validate_request(&request, &task.request_hash))?;
            Ok((candidate, Some((task, request))))
        }
        (None, Some(path)) => {
            let candidate = checked(protocol::load_candidate(path))?;
            if candidate.manifest.request_blake3.is_some() {
                return Err(error(
                    "this Vox result belongs to a specific Wave request; open that project's pending task",
                ));
            }
            Ok((candidate, None))
        }
        _ => Err(error("choose exactly one Vox result")),
    }
}
pub(crate) fn review(
    session: &LibrarySession,
    home: &Path,
    preview: &Path,
    input: &str,
) -> Result<String> {
    private_project(session)?;
    let selection: Selection = decode(input)?;
    let (candidate, task) = load_selected(session, home, &selection)?;
    let path = checked(store::preserve_preview(preview, &candidate))?;
    let mix = if let Some((_, request)) = &task {
        let saved = session
            .catalog
            .with_transaction(|tx| check_target(tx, request))?;
        let asset = AssetId::new();
        let edit = checked(dub_assembly(
            &saved.assembly,
            request.mode,
            request.target.placement(),
            asset,
            candidate.manifest.duration_ms,
            "Vox",
        ))?;
        Some(json!({
            "document": edit.document, "revision_id": saved.revision_id,
            "source": {
                "clipId": edit.clip_id, "assetId": asset, "path": path,
                "unadjustedPreviewMillis": candidate.manifest.duration_ms
            }
        }))
    } else {
        None
    };
    encode(&json!({
        "manifest":candidate.manifest, "manifest_hash":candidate.manifest_hash,
        "preview_path":path, "request":task.map(|(_,request)|request), "mix":mix
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct ApplySpec {
    selection: Selection,
    manifest_hash: String,
    project_id: Option<SoundAssemblyId>,
    revision_id: Option<i64>,
    placement: Option<Placement>,
    overlay_name: String,
}

fn ensure_project_source(
    root: &Path,
    candidate: &Candidate,
    tx: &Transaction<'_>,
) -> Result<AssetId> {
    let manifest = &candidate.manifest;
    let hash: ContentHash = manifest.audio_blake3.parse().map_err(error)?;
    if let AssetLookup::Found(asset) = echo_catalog::find_by_content_hash(tx, hash)? {
        // Do not refresh a pre-existing Original's path or membership on deduplication.
        let path = root.join(&asset.original.path);
        if !path.canonicalize().map_err(error)?.starts_with(root)
            || echo_core::hash_file(&path).map_err(error)? != hash
            || asset.original.duration_millis != Some(manifest.duration_ms)
            || !echo_catalog::asset_source_disclosure(tx, asset.id)?.has_generated_source()
        {
            return Err(error(
                "existing source identity or AI disclosure conflicts with the Vox result",
            ));
        }
        return Ok(asset.id);
    }
    let media = root.join("media");
    checked(store::private_dir(&media))?;
    let folder = media.join(&manifest.audio_blake3);
    checked(store::private_dir(&folder))?;
    let absolute = folder.join("vox-voice.wav");
    if checked(store::exists(&absolute))? {
        if protocol::digest(&checked(protocol::read_bounded(
            &absolute,
            manifest.audio_bytes,
        ))?) != manifest.audio_blake3
        {
            return Err(error("owned project media has conflicting bytes"));
        }
    } else {
        checked(store::publish(&absolute, &candidate.audio))?;
    }
    let probe = echo_bridge::probe(&absolute).map_err(|e| error(e.message))?;
    if !probe.has_audio
        || probe.codec_name != "pcm_s16le"
        || probe.bit_depth != 16
        || probe.sample_rate != manifest.sample_rate_hz
        || probe.channel_count != u32::from(manifest.channels)
        || probe.duration_millis != manifest.duration_ms
        || !probe.metadata.iter().any(|entry| {
            entry.key.eq_ignore_ascii_case("comment")
                && echo_domain::decode_portable_disclosure(&entry.value).is_some_and(|kinds| {
                    kinds.contains(&echo_domain::SourceDisclosureKind::AiGenerated)
                })
        })
    {
        return Err(error(
            "Wave could not resolve the exact PCM audio and AI source disclosure",
        ));
    }
    let relative = Path::new("media")
        .join(&manifest.audio_blake3)
        .join("vox-voice.wav");
    let asset = match echo_catalog::register_asset(
        tx,
        &AssetRegistrationInput {
            content_hash: hash,
            path: &relative,
            size_bytes: manifest.audio_bytes,
            codec: Some(&probe.codec_name),
            duration_millis: Some(manifest.duration_ms),
            recorded_at_millis: None,
            imported_at_millis: now_millis(),
        },
    )? {
        RegisterAsset::Created(asset) => asset,
        RegisterAsset::Existed(_) => {
            return Err(error("project source changed during voice admission"));
        }
    };
    echo_catalog::set_sound_membership(tx, &asset.id.to_string(), false, false, "voice")?;
    echo_catalog::record_source_metadata(
        tx,
        asset.id,
        &echo_catalog::SourceMetadata {
            container_format: probe.container_format,
            sample_rate: probe.sample_rate,
            channel_count: probe.channel_count,
            entries: probe
                .metadata
                .into_iter()
                .map(|item| echo_catalog::SourceMetadataEntry {
                    key: item.key,
                    value: item.value,
                })
                .collect(),
        },
        None,
    )?;
    Ok(asset.id)
}

fn empty_project(tx: &Transaction<'_>) -> Result<()> {
    let count: i64 = sql(tx.query_row(
        "SELECT (SELECT count(*) FROM assets)+(SELECT count(*) FROM sound_assemblies)",
        [],
        |r| r.get(0),
    ))?;
    if count != 0 {
        return Err(error("select a timeline target in this existing project"));
    }
    Ok(())
}
fn new_voice_document(
    id: SoundAssemblyId,
    asset_id: AssetId,
    duration: u64,
    name: &str,
) -> Result<(SoundAssembly, AssemblyClipId)> {
    let clip_id = AssemblyClipId::new();
    let clip = AssemblyClip::new(
        clip_id,
        asset_id,
        0,
        0,
        duration,
        0,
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
        AssemblyTrackId::new(),
        name.into(),
        0,
        0,
        false,
        false,
        vec![clip],
    )
    .map_err(error)?;
    let doc = SoundAssembly::new(id, name.into(), AssemblyMaster::standard(), vec![track])
        .map_err(error)?;
    Ok((doc, clip_id))
}

pub(crate) fn apply(session: &LibrarySession, home: &Path, input: &str) -> Result<String> {
    let root = private_project(session)?;
    let spec: ApplySpec = decode(input)?;
    if spec.overlay_name.trim().is_empty() || spec.overlay_name.chars().count() > 80 {
        return Err(error("invalid voice track name"));
    }
    let (candidate, task) = load_selected(session, home, &spec.selection)?;
    if candidate.manifest_hash != spec.manifest_hash {
        return Err(error(
            "Vox result changed since your review; review it again",
        ));
    }
    let project_id = match &task {
        Some((_, request)) => request.target.project_id,
        None => spec.project_id.unwrap_or_default(),
    };
    if task.is_some() && spec.project_id != Some(project_id) {
        return Err(error("Vox request belongs to a different project"));
    }
    let standalone_key = format!(
        "{STANDALONE_PREFIX}{project_id}/{}",
        candidate.manifest.request_id
    );
    let dir = if let Some((_, request)) = &task {
        store::task_dir(home, request.request_id)
    } else {
        home.join("standalone")
            .join(project_id.to_string())
            .join(candidate.manifest.request_id.to_string())
    };
    let _guard = checked(store::lock(&dir))?;
    checked(store::ensure_unconsumed(&dir))?;
    let receipt=session.catalog.with_transaction(|tx|->Result<Receipt>{
        // All authoritative checks and writes are in one Catalog transaction.
        let mut saved=None;
        let mut fixed=None;
        let mut task_record=None;
        if let Some((reviewed,request))=&task {
            let (current,stored)=read_task(tx,request.request_id)?;
            pending(&current)?;
            if &current!=reviewed || &stored!=request {return Err(error("Vox request changed"));}
            let directory=checked(store::check_request_file(home,request.request_id,current.request_json.as_bytes()))?;
            checked(store::ensure_unconsumed(&directory))?;
            let revision=check_target(tx,request)?;
            if spec.revision_id!=Some(revision.revision_id) {return Err(error("the displayed project revision is stale"));}
            checked(candidate.validate_request(request,&current.request_hash))?;
            saved=Some(revision);
            fixed=Some((request.mode,request.target.placement()));
            task_record=Some(current);
        } else if let Some(placement)=spec.placement {
            if spec.project_id!=Some(placement.project_id) || spec.revision_id!=Some(placement.revision_id) {return Err(error("the displayed project revision is stale"));}
            if read_meta::<Receipt>(tx,&standalone_key)?.is_some(){return Err(error("Vox clip was already adopted in this project"));}
            saved=Some(placement.validate(tx)?);
            fixed=Some((placement.mode,placement.domain()));
            checked(candidate.validate_budget(placement.mode,placement.start_ms,placement.end_ms))?;
        } else {
            if spec.project_id.is_some() || spec.revision_id.is_some() {return Err(error("choose a timeline placement")); }
            empty_project(tx)?;
        }
        // Check the full geometry and limits before admitting media. Recompute
        // with the actual registered asset ID after validation.
        if let (Some(revision),Some((mode,placement)))=(&saved,fixed) {
            checked(dub_assembly(&revision.assembly,mode,placement,AssetId::new(),candidate.manifest.duration_ms,&spec.overlay_name))?;
        } else {
            new_voice_document(project_id,AssetId::new(),candidate.manifest.duration_ms,&spec.overlay_name)?;
        }
        let asset_id=ensure_project_source(&root,&candidate,tx)?;
        echo_catalog::record_vox_source(tx,asset_id,&candidate.manifest_hash,
            &serde_json::to_value(&candidate.manifest).map_err(error)?)?;
        let (document,clip_id)=if let (Some(revision),Some((mode,placement)))=(&saved,fixed){
            let dubbed=checked(dub_assembly(&revision.assembly,mode,placement,asset_id,candidate.manifest.duration_ms,&spec.overlay_name))?;
            (dubbed.document,dubbed.clip_id)
        } else {
            new_voice_document(project_id,asset_id,candidate.manifest.duration_ms,&spec.overlay_name)?
        };
        let revision=echo_catalog::record_sound_assembly(tx,&document,now_millis())?;
        echo_catalog::attach_project_material(tx,&project_id.to_string(),&asset_id.to_string())?;
        let receipt=Receipt { request_id:candidate.manifest.request_id,result_manifest_hash:candidate.manifest_hash.clone(),manifest:candidate.manifest.clone(),
            project_id,revision_id:revision.revision_id,asset_id,clip_id };
        if let Some(mut record)=task_record {
            record.state=State::Applied; record.receipt=Some(receipt.clone());
            write_meta(tx,&key(receipt.request_id),&record)?;
        } else {
            write_meta(tx,&standalone_key,&receipt)?;
        }
        // Durable fail-closed fence written after the SQL mutations succeeded,
        // before commit. A crash or uncertain commit cannot permit a second
        // project copy to apply the same request. The saved Catalog receipt is
        // authoritative after commit; a fence alone is an unresolved adoption.
        checked(store::publish_json(&store::fence(&dir),&json!({"schema":"wave.vox-adoption/1","request_id":receipt.request_id,"result_manifest_hash":receipt.result_manifest_hash,"project_id":project_id})))?;
        Ok(receipt)
    })?;
    // Informational only. Failure here cannot reverse a committed edit.
    let _ = store::publish_json(
        &dir.join("applied.json"),
        &json!({"schema":"echo.vox-dubbing-applied/1","request_id":receipt.request_id,"audio_blake3":receipt.manifest.audio_blake3,"project_id":receipt.project_id,"revision_id":receipt.revision_id}),
    );
    encode(&receipt)
}

#[cfg(test)]
mod tests;
