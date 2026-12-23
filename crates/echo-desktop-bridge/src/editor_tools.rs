//! Exclusive saved-state tool sessions. Typed requests share the existing
//! private-session, AdjustmentGraph and Catalog owners, never GUI draft state.
mod delivery;
mod handoff;
pub(crate) mod headless;
pub(crate) mod project_input;
mod protocol;
mod publication;
mod timeline;
use crate::session::{LibrarySession, SessionError, now_millis};
use delivery::DeliveryProfile;
use echo_catalog::{CatalogError, CatalogErrorKind, EditorToolReceipt};
use echo_domain::{AdjustmentGraph, AudioAsset};
use protocol::{Base, Equalizer, Fades, RenderControls, RenderJob, Request, Trim, error};
use rusqlite::Transaction;
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use timeline::SourceSegment;

type Result<T> = std::result::Result<T, SessionError>;
fn failure(message: impl std::fmt::Display) -> SessionError {
    SessionError {
        message: message.to_string(),
    }
}
fn constraint(message: impl Into<String>) -> CatalogError {
    CatalogError::new(CatalogErrorKind::Constraint, message)
}
fn digest(value: &impl serde::Serialize) -> Result<String> {
    Ok(blake3::hash(&serde_json::to_vec(value).map_err(failure)?)
        .to_hex()
        .to_string())
}

// Real hosts retain .editor-host.lock before any bootstrap or writable open.
// Internal owners remain private; callers cannot attach a GUI working store.
pub(crate) fn open(root: &Path, new_id: &str) -> std::result::Result<Box<LibrarySession>, String> {
    open_with_input(root, new_id, None)
}
pub(crate) fn preflight(
    root: &Path,
    new_id: &str,
    project_hash: Option<&str>,
) -> std::result::Result<(), String> {
    let catalog = echo_catalog::open_catalog_read_only(&root.join("catalog.sqlite")).map_err(
        |e| match e {
            echo_catalog::ReadOnlyCatalogError::UnsupportedStorage(message) => {
                format!("[session_recovery_required] {message}")
            }
            error => error.to_string(),
        },
    )?;
    catalog
        .with_transaction(|tx| {
            crate::editor_session::verify_private(tx).map_err(constraint)?;
            let identity = echo_catalog::editor_tool_identity(tx)?;
            if new_id.is_empty() && identity.is_none() {
                return Err(constraint(
                    "not a tool-owned session; GUI sessions cannot be attached",
                ));
            }
            if !new_id.is_empty() && identity.is_some() {
                return Err(constraint(if project_hash.is_some() {
                    "[unsupported_project_scope] saved project contains private tool metadata"
                } else {
                    "tool session already exists"
                }));
            }
            Ok(())
        })
        .map_err(|e| e.to_string())
}
fn open_with_input(
    root: &Path,
    new_id: &str,
    project_hash: Option<&str>,
) -> std::result::Result<Box<LibrarySession>, String> {
    preflight(root, new_id, project_hash)?;
    let session = crate::editor_session::open(root)?;
    if !new_id.is_empty() {
        session
            .catalog()
            .with_transaction(|tx| match project_hash {
                Some(hash) => echo_catalog::initialize_editor_tool_project(tx, new_id, hash),
                None => echo_catalog::initialize_editor_tool_identity(tx, new_id),
            })
            .map_err(|e| e.to_string())?;
    }
    verified_snapshot(&session).map_err(|e| e.message)?;
    Ok(Box::new(session))
}

struct Snapshot {
    base: Base,
    graph: AdjustmentGraph,
    asset: AudioAsset,
    path: PathBuf,
}
fn stored_snapshot(tx: &Transaction<'_>, root: &Path) -> Result<Snapshot> {
    let identity = echo_catalog::editor_tool_identity(tx)?
        .ok_or_else(|| failure("not a tool-owned session"))?;
    let mut assets = echo_catalog::list_assets(tx)?;
    if assets.len() != 1 {
        return Err(failure("tool session requires exactly one source"));
    }
    let asset = assets.remove(0);
    if asset.original.path.is_absolute()
        || asset
            .original
            .path
            .components()
            .any(|p| matches!(p, std::path::Component::ParentDir))
    {
        return Err(failure("tool source must be owned by its private session"));
    }
    let saved = echo_catalog::latest_adjustment_graph(tx, asset.id)?;
    let revision = saved.as_ref().map_or(0, |s| s.revision_id);
    let graph = match saved {
        Some(s) => s.graph,
        None => AdjustmentGraph::identity(
            asset
                .original
                .duration_millis
                .ok_or_else(|| failure("source duration unavailable"))?,
        )
        .map_err(failure)?,
    };
    let base = Base {
        session_id: identity,
        asset_id: asset.id.to_string(),
        content_hash_blake3: asset.original.content_hash.to_string(),
        adjustment_revision: revision,
        graph_hash_blake3: digest(&graph)?,
    };
    Ok(Snapshot {
        base,
        graph,
        path: root.join(&asset.original.path),
        asset,
    })
}
fn root(session: &LibrarySession) -> Result<&Path> {
    session
        .catalog_path()
        .parent()
        .ok_or_else(|| failure("session root unavailable"))
}
fn verify_source(snapshot: &Snapshot, root: &Path) -> Result<()> {
    let path = snapshot.path.canonicalize().map_err(failure)?;
    if !path.starts_with(root.canonicalize().map_err(failure)?) || !path.is_file() {
        return Err(failure("source escaped private session"));
    }
    if echo_core::hash_file(&path).map_err(failure)?.to_string()
        != snapshot.base.content_hash_blake3
    {
        return Err(failure(
            "source bytes no longer match the imported Original",
        ));
    }
    Ok(())
}
fn verified_snapshot(session: &LibrarySession) -> Result<Snapshot> {
    let root = root(session)?;
    let snapshot = session
        .catalog()
        .with_transaction(|tx| stored_snapshot(tx, root))?;
    verify_source(&snapshot, root)?;
    Ok(snapshot)
}
fn check_base(actual: &Base, expected: &Base) -> Result<()> {
    if actual != expected {
        return Err(failure(
            "[base_conflict] saved source or adjustment changed",
        ));
    }
    Ok(())
}
fn receipt(tx: &Transaction<'_>, key: &str, hash: &str) -> Result<Option<Value>> {
    echo_catalog::editor_tool_receipt(tx, key)?
        .map(|r| {
            if r.request_hash != hash {
                return Err(failure(
                    "[request_key_conflict] key belongs to a different request",
                ));
            }
            serde_json::from_str(&r.payload_json).map_err(failure)
        })
        .transpose()
}
fn store(tx: &Transaction<'_>, key: &str, hash: &str, payload: &Value) -> Result<()> {
    echo_catalog::store_editor_tool_receipt(
        tx,
        key,
        &EditorToolReceipt {
            request_hash: hash.into(),
            payload_json: payload.to_string(),
        },
    )?;
    Ok(())
}
fn no_pending(tx: &Transaction<'_>) -> Result<()> {
    if let Some(key) = echo_catalog::editor_tool_pending_export(tx)? {
        return Err(failure(format!(
            "[pending_export] retry export request {key} before editing or exporting again"
        )));
    }
    if let Some(key) = echo_catalog::editor_tool_pending_handoff(tx)? {
        return Err(failure(format!(
            "[pending_handoff] retry handoff request {key} before editing or publishing again"
        )));
    }
    Ok(())
}
pub(crate) fn capabilities() -> String {
    protocol::capabilities().to_string()
}
fn identity_timeline(graph: &AdjustmentGraph) -> bool {
    echo_domain::EditTimeline::identity(graph.trim_start_millis(), graph.trim_end_millis())
        .is_ok_and(|identity| &identity == graph.edit_timeline())
}
fn edit_controls(graph: &AdjustmentGraph) -> Value {
    json!({"gain_centibels":graph.gain_centibels(),
        "trim":{"start_millis":graph.trim_start_millis(),"end_millis":graph.trim_end_millis()},
        "fades":{"in_millis":graph.fade_in_millis(),"out_millis":graph.fade_out_millis()},
        "low_cut_hertz":graph.low_cut_hertz(),"equalizer":Equalizer::from_domain(graph.equalizer()),"segments":timeline::from_domain(graph.edit_timeline())})
}
fn snapshot_response(session: &LibrarySession) -> Result<Value> {
    let snapshot = verified_snapshot(session)?;
    let probe = echo_bridge::probe(&snapshot.path).map_err(|e| failure(e.message))?;
    let pending = session
        .catalog()
        .with_transaction(echo_catalog::editor_tool_pending_export)?;
    let input_project_hash = session
        .catalog()
        .with_transaction(echo_catalog::editor_tool_input_project_hash)?;
    let pending_handoff = session
        .catalog()
        .with_transaction(echo_catalog::editor_tool_pending_handoff)?;
    let edit_context = json!({"current_controls":edit_controls(&snapshot.graph),
        "source_duration_millis":snapshot.asset.original.duration_millis,
        "trim_change_supported":identity_timeline(&snapshot.graph),
        "trim_change_with_segments_replacement_supported":true,
        "segments_coordinates":"absolute_original_milliseconds",
        "saved_effect_constraints_require_validation":true,
        "fade_sum_maximum_millis_for_current_trim":snapshot.graph.trim_end_millis()-snapshot.graph.trim_start_millis(),
        "pending_publication":pending.is_some() || pending_handoff.is_some()});
    Ok(
        json!({"schema_version":1,"ok":true,"command":"snapshot","base":snapshot.base,"source_bytes_verified":true,"source_sample_rate":probe.sample_rate,"source_channels":probe.channel_count,"source_duration_millis":snapshot.asset.original.duration_millis,"saved_graph":snapshot.graph,"pending_export_request_key":pending,"pending_handoff_request_key":pending_handoff,"state_scope":"saved_private_session","session_root":root(session)?,"input_project_hash_blake3":input_project_hash,"edit_context":edit_context}),
    )
}
fn adjusted_graph(
    snapshot: &Snapshot,
    gain: i16,
    trim: Option<&Trim>,
    fades: Option<&Fades>,
    low_cut_hertz: Option<u16>,
    equalizer: Option<&Equalizer>,
    segments: Option<&[SourceSegment]>,
) -> Result<AdjustmentGraph> {
    let mut graph = snapshot.graph.with_gain_centibels(gain).map_err(failure)?;
    if low_cut_hertz.is_some() || equalizer.is_some() {
        graph = graph
            .with_tone_controls(
                snapshot
                    .asset
                    .original
                    .duration_millis
                    .ok_or_else(|| failure("source duration unavailable"))?,
                low_cut_hertz.unwrap_or(graph.low_cut_hertz()),
                equalizer.map_or(graph.equalizer(), |e| e.domain()),
            )
            .map_err(failure)?;
    }
    if trim.is_none() && fades.is_none() && segments.is_none() {
        return Ok(graph);
    }
    let start = trim.map_or(graph.trim_start_millis(), |v| v.start_millis);
    let end = trim.map_or(graph.trim_end_millis(), |v| v.end_millis);
    let replacement = segments
        .map(|values| timeline::domain(start, end, values))
        .transpose()
        .map_err(failure)?;
    graph
        .with_source_edits(
            snapshot
                .asset
                .original
                .duration_millis
                .ok_or_else(|| failure("source duration unavailable"))?,
            start,
            end,
            fades.map_or(graph.fade_in_millis(), |v| v.in_millis),
            fades.map_or(graph.fade_out_millis(), |v| v.out_millis),
            replacement,
        )
        .map_err(failure)
}
fn dispatch(session: &LibrarySession, request: Request) -> Result<Value> {
    let hash = digest(&request)?;
    match request {
        Request::Capabilities {} => Ok(protocol::capabilities()),
        Request::Quit {} => Ok(json!({"schema_version":1,"ok":true,"command":"quit"})),
        Request::Snapshot {} => snapshot_response(session),
        Request::Validate {
            base,
            gain_centibels,
            trim,
            fades,
            low_cut_hertz,
            equalizer,
            segments,
        } => {
            let snapshot = verified_snapshot(session)?;
            check_base(&snapshot.base, &base)?;
            session.catalog().with_transaction(no_pending)?;
            let graph = adjusted_graph(
                &snapshot,
                gain_centibels,
                trim.as_ref(),
                fades.as_ref(),
                low_cut_hertz,
                equalizer.as_ref(),
                segments.as_deref(),
            )?;
            Ok(
                json!({"schema_version":1,"ok":true,"command":"validate","base":snapshot.base,
                "proposed_graph_hash_blake3":digest(&graph)?,"controls":edit_controls(&graph),
                "planned_output_duration_millis":graph.edit_timeline().output_duration_millis(),
                "would_change_graph":graph != snapshot.graph,"authored_revision_appended":false,"render_checked":false}),
            )
        }
        Request::Handoff {
            request_key,
            base,
            destination,
        } => handoff::request(session, &request_key, &hash, &base, &destination),
        Request::Apply {
            request_key,
            base,
            gain_centibels,
            expected_graph_hash_blake3,
            trim,
            fades,
            low_cut_hertz,
            equalizer,
            segments,
        } => {
            if let Some(value) = session
                .catalog()
                .with_transaction(|tx| receipt(tx, &request_key, &hash))?
            {
                return Ok(value);
            }
            let snapshot = verified_snapshot(session)?;
            check_base(&snapshot.base, &base)?;
            let graph = adjusted_graph(
                &snapshot,
                gain_centibels,
                trim.as_ref(),
                fades.as_ref(),
                low_cut_hertz,
                equalizer.as_ref(),
                segments.as_deref(),
            )?;
            if let Some(expected) = expected_graph_hash_blake3 {
                if expected != digest(&graph)? {
                    return Err(failure(
                        "[reviewed_graph_conflict] edit parameters differ from the reviewed graph; validate or preview these parameters before applying",
                    ));
                }
            }
            session.catalog().with_transaction(|tx| {
                if let Some(value)=receipt(tx,&request_key,&hash)? { return Ok(value); }
                no_pending(tx)?;
                check_base(&stored_snapshot(tx,root(session)?)?.base,&base)?;
                let revision=echo_catalog::record_adjustment_graph(tx,snapshot.asset.id,graph.clone(),now_millis())?.revision_id;
                let new_base=Base{adjustment_revision:revision,graph_hash_blake3:digest(&graph)?,..base};
                let value=json!({"schema_version":1,"ok":true,"command":"apply","request_key":request_key,"request_hash":hash,"base":new_base});
                store(tx,&request_key,&hash,&value)?;
                Ok(value)
            })
        }
        Request::Preview {
            base,
            gain_centibels,
            timeout_ms,
            trim,
            fades,
            low_cut_hertz,
            equalizer,
            segments,
        } => render_job(
            session,
            base,
            gain_centibels,
            trim.as_ref(),
            fades.as_ref(),
            low_cut_hertz,
            equalizer.as_ref(),
            segments.as_deref(),
            timeout_ms,
            None,
            String::new(),
            hash,
            None,
        ),
        Request::Export {
            request_key,
            base,
            destination,
            timeout_ms,
            profile,
        } => {
            if let Some(value) = session
                .catalog()
                .with_transaction(|tx| receipt(tx, &request_key, &hash))?
            {
                if value.get("status").and_then(Value::as_str) == Some("prepared") {
                    return publication::recover(session, value);
                }
                return Ok(value);
            }
            let snapshot = verified_snapshot(session)?;
            render_job(
                session,
                base,
                snapshot.graph.gain_centibels(),
                None,
                None,
                None,
                None,
                None,
                timeout_ms,
                Some(request_key),
                destination,
                hash,
                profile,
            )
        }
    }
}
#[allow(clippy::too_many_arguments)]
fn render_job(
    session: &LibrarySession,
    base: Base,
    gain: i16,
    trim: Option<&Trim>,
    fades: Option<&Fades>,
    low_cut_hertz: Option<u16>,
    equalizer: Option<&Equalizer>,
    segments: Option<&[SourceSegment]>,
    timeout: u32,
    key: Option<String>,
    destination: String,
    hash: String,
    profile: Option<DeliveryProfile>,
) -> Result<Value> {
    if !(1..=protocol::MAX_TIMEOUT_MS).contains(&timeout) {
        return Err(failure("timeout_ms must be between 1 and 30000"));
    }
    let snapshot = verified_snapshot(session)?;
    check_base(&snapshot.base, &base)?;
    let graph = adjusted_graph(
        &snapshot,
        gain,
        trim,
        fades,
        low_cut_hertz,
        equalizer,
        segments,
    )?;
    session.catalog().with_transaction(no_pending)?;
    let effective_profile = profile.clone().unwrap_or_default();
    effective_profile.validate(true)?;
    let destination = if key.is_some() {
        publication::new_destination(session, &destination, effective_profile.format.extension())?
    } else {
        let directory = root(session)?.join("cache/tool-previews");
        std::fs::create_dir_all(&directory).map_err(failure)?;
        directory
            .join(format!("{}.wav", uuid::Uuid::new_v4()))
            .to_string_lossy()
            .into_owned()
    };
    let job = RenderJob {
        source_disclosure_comment: session.export_source_disclosure(&base.asset_id, 0)?,
        base,
        source_path: snapshot.path.to_string_lossy().into_owned(),
        destination,
        gain_centibels: gain,
        timeout_ms: timeout,
        request_key: key,
        request_hash: hash,
        profile,
        controls: Some(RenderControls {
            trim_start_millis: graph.trim_start_millis(),
            trim_end_millis: graph.trim_end_millis(),
            fade_in_millis: graph.fade_in_millis(),
            fade_out_millis: graph.fade_out_millis(),
            identity_timeline: identity_timeline(&graph),
            low_cut_hertz: Some(graph.low_cut_hertz()),
            equalizer: Some(Equalizer::from_domain(graph.equalizer())),
            segments: Some(timeline::from_domain(graph.edit_timeline())),
        }),
    };
    Ok(json!({"internal_render_job":job}))
}
pub(crate) fn request(session: &LibrarySession, input: &str) -> String {
    let value = serde_json::from_str::<Request>(input)
        .map_err(failure)
        .and_then(|r| dispatch(session, r));
    value
        .unwrap_or_else(|e| {
            let code = if e.message.contains("[base_conflict]") {
                "base_conflict"
            } else if e.message.contains("[reviewed_graph_conflict]") {
                "reviewed_graph_conflict"
            } else if e.message.contains("[request_key_conflict]") {
                "request_key_conflict"
            } else if e.message.contains("[encoder_unavailable]") {
                "encoder_unavailable"
            } else if e.message.contains("[pending_handoff]") {
                "pending_handoff"
            } else if e.message.contains("[pending_export]") {
                "pending_export"
            } else {
                "request_rejected"
            };
            let mut response = error(code, e.message);
            if code == "base_conflict" {
                if let Ok(current) = verified_snapshot(session) {
                    response["current_base"] = json!(current.base);
                    response["recovery"] = json!("snapshot_then_preview_with_new_request_key");
                }
            }
            response
        })
        .to_string()
}
pub(crate) fn finish(
    session: &LibrarySession,
    job: &str,
    candidate: &str,
    evidence: &str,
    remaining_ms: u32,
) -> String {
    publication::finish(session, job, candidate, evidence, remaining_ms)
        .unwrap_or_else(|e| error("render_rejected", e.message))
        .to_string()
}

#[cfg(test)]
mod tests;
