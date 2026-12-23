//! Candidate validation, no-clobber publication and durable export recovery.
use super::protocol::{AudioEvidence, PendingExport, RenderJob};
use super::*;
use std::{
    fs,
    time::{Duration, Instant},
};

pub(super) fn new_destination(
    session: &LibrarySession,
    destination: &str,
    extension: &str,
) -> Result<String> {
    let path = Path::new(destination);
    if !path.is_absolute()
        || path
            .extension()
            .and_then(|s| s.to_str())
            .is_none_or(|s| !s.eq_ignore_ascii_case(extension))
    {
        return Err(failure(format!(
            "destination must be an absolute new .{extension} path"
        )));
    }
    session.validate_export_destination(destination)?;
    if fs::symlink_metadata(path).is_ok() {
        return Err(failure(
            "destination already exists; export never replaces files",
        ));
    }
    let parent = path
        .parent()
        .ok_or_else(|| failure("destination parent unavailable"))?
        .canonicalize()
        .map_err(failure)?;
    Ok(parent
        .join(
            path.file_name()
                .ok_or_else(|| failure("destination filename unavailable"))?,
        )
        .to_string_lossy()
        .into_owned())
}
fn check_audio(path: &Path, evidence: &AudioEvidence, profile: &DeliveryProfile) -> Result<String> {
    profile.validate(false)?;
    let metadata = fs::symlink_metadata(path).map_err(failure)?;
    if !metadata.is_file()
        || metadata.len() != evidence.size_bytes
        || evidence.sample_rate != profile.sample_rate
        || evidence.channel_count != profile.channels
        || evidence.bit_depth != profile.format.bit_depth()
        || evidence.frame_count == 0
        || !evidence.integrated_lufs.is_finite()
        || !evidence.true_peak_dbtp.is_finite()
    {
        return Err(failure("candidate does not match native delivery evidence"));
    }
    fs::File::open(path)
        .and_then(|f| f.sync_all())
        .map_err(failure)?;
    let probe = echo_bridge::probe(path).map_err(|e| failure(e.message))?;
    if !profile.matches_probe(&probe, evidence.frame_count) {
        return Err(failure("candidate probe does not match native render"));
    }
    Ok(echo_core::hash_file(path).map_err(failure)?.to_string())
}
fn validate_job(session: &LibrarySession, job: &RenderJob) -> Result<Snapshot> {
    let snapshot = verified_snapshot(session)?;
    check_base(&snapshot.base, &job.base)?;
    if snapshot.path != Path::new(&job.source_path)
        || session.export_source_disclosure(&job.base.asset_id, 0)? != job.source_disclosure_comment
    {
        return Err(failure("render source or disclosure changed"));
    }
    Ok(snapshot)
}
// Hash equality alone cannot establish ownership of a pre-existing target.
pub(super) fn same_file_identity(candidate: &Path, destination: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        match (
            fs::symlink_metadata(candidate),
            fs::symlink_metadata(destination),
        ) {
            (Ok(a), Ok(b)) => {
                a.is_file() && b.is_file() && a.dev() == b.dev() && a.ino() == b.ino()
            }
            _ => false,
        }
    }
    #[cfg(not(unix))]
    {
        let _ = (candidate, destination);
        false
    }
}
fn pending_value(pending: &PendingExport) -> Value {
    json!({"status":"prepared","pending":pending})
}
fn partial(pending: &PendingExport, published: bool, message: impl std::fmt::Display) -> Value {
    json!({"schema_version":1,"ok":false,"command":"export","status":if published {"published_unrecorded"} else {"prepared_unresolved"},"request_key":pending.job.request_key,"request_hash":pending.job.request_hash,"destination":pending.job.destination,"output_path":if published {Some(&pending.job.destination)} else {None},"output_hash_blake3":pending.candidate_hash_blake3,"candidate_path":pending.candidate_path,"retain_candidate":true,"error":{"code":"pending_export","message":message.to_string()}})
}
fn finalize(session: &LibrarySession, pending: &PendingExport) -> Result<Value> {
    validate_job(session, &pending.job)?;
    if check_audio(
        Path::new(&pending.job.destination),
        &pending.evidence,
        &pending.job.profile.clone().unwrap_or_default(),
    )? != pending.candidate_hash_blake3
    {
        return Err(failure("published file changed"));
    }
    let job = &pending.job;
    let e = &pending.evidence;
    let record = session.verified_render_export_record(
        &job.base.asset_id,
        job.base.adjustment_revision,
        &job.destination,
        job.profile.clone().unwrap_or_default().format.name(),
        e.sample_rate,
        e.channel_count,
        e.bit_depth,
        e.frame_count,
        e.size_bytes,
        e.integrated_lufs,
        e.true_peak_dbtp,
    )?;
    let key = job
        .request_key
        .as_deref()
        .ok_or_else(|| failure("export request key unavailable"))?;
    session.catalog().with_transaction(|tx| {
        check_base(&stored_snapshot(tx,root(session)?)?.base,&job.base)?;
        LibrarySession::verify_export_disclosure(tx,&job.base.asset_id,0,&e.source_disclosure_comment)?;
        let export=echo_catalog::record_render_export(tx,&record)?;
        let value=json!({"schema_version":1,"ok":true,"command":"export","status":"published","request_key":key,"request_hash":job.request_hash,"base":job.base,"export_id":export.id,"output_path":job.destination,"output_hash_blake3":pending.candidate_hash_blake3,"profile":job.profile.clone().unwrap_or_default(),"audio":e});
        store(tx,key,&job.request_hash,&value)?;
        echo_catalog::set_editor_tool_pending_export(tx,None)?;
        Ok(value)
    })
}
fn publish(session: &LibrarySession, pending: &PendingExport, deadline: Option<Instant>) -> Value {
    let candidate = Path::new(&pending.candidate_path);
    let destination = Path::new(&pending.job.destination);
    let mut published = same_file_identity(candidate, destination);
    let result = (|| -> Result<Value> {
        if check_audio(
            candidate,
            &pending.evidence,
            &pending.job.profile.clone().unwrap_or_default(),
        )? != pending.candidate_hash_blake3
        {
            return Err(failure("prepared candidate changed"));
        }
        validate_job(session, &pending.job)?;
        session.validate_export_destination(&pending.job.destination)?;
        if !published {
            if fs::symlink_metadata(destination).is_ok() {
                return Err(failure(
                    "destination exists without proof that this request published it; preserved for manual resolution",
                ));
            }
            if deadline.is_some_and(|d| Instant::now() >= d) {
                return Err(failure(
                    "deadline elapsed before publication; retry the same export request",
                ));
            }
            // Never fall back to rename/copy: these can overwrite a racing target.
            fs::hard_link(candidate, destination).map_err(failure)?;
            published = true;
        }
        // After linking, cancellation cannot pretend no file was created.
        let value = finalize(session, pending)?;
        let _ = fs::remove_file(candidate);
        Ok(value)
    })();
    result.unwrap_or_else(|e| partial(pending, published, e.message))
}
pub(super) fn recover(session: &LibrarySession, value: Value) -> Result<Value> {
    let pending: PendingExport = serde_json::from_value(
        value
            .get("pending")
            .cloned()
            .ok_or_else(|| failure("invalid prepared receipt"))?,
    )
    .map_err(failure)?;
    let key = pending
        .job
        .request_key
        .as_deref()
        .ok_or_else(|| failure("missing prepared key"))?;
    let active = session
        .catalog()
        .with_transaction(echo_catalog::editor_tool_pending_export)?;
    if active.as_deref() != Some(key) {
        return Err(failure("prepared export pointer mismatch"));
    }
    // A retry has its own bounded publication deadline; it does not re-render.
    Ok(publish(
        session,
        &pending,
        Some(Instant::now() + Duration::from_millis(u64::from(pending.job.timeout_ms))),
    ))
}
pub(super) fn finish(
    session: &LibrarySession,
    job_json: &str,
    candidate: &str,
    evidence_json: &str,
    remaining_ms: u32,
) -> Result<Value> {
    let deadline = Instant::now() + Duration::from_millis(u64::from(remaining_ms));
    let job: RenderJob = serde_json::from_str(job_json).map_err(failure)?;
    let evidence: AudioEvidence = serde_json::from_str(evidence_json).map_err(failure)?;
    let candidate = Path::new(candidate);
    if !candidate.is_absolute()
        || candidate
            .parent()
            .and_then(|p| p.canonicalize().ok())
            .as_deref()
            != Path::new(&job.destination).parent()
        || !candidate
            .file_name()
            .is_some_and(|n| n.to_string_lossy().starts_with(".echo-tool-"))
    {
        return Err(failure(
            "candidate must be an exclusive sibling of the destination",
        ));
    }
    let snapshot = validate_job(session, &job)?;
    // Derive the reviewed graph from this byte-verified base and the actual
    // native job controls; it is not an extra persisted client assertion.
    let trim = job.controls.as_ref().map(|c| Trim {
        start_millis: c.trim_start_millis,
        end_millis: c.trim_end_millis,
    });
    let fades = job.controls.as_ref().map(|c| Fades {
        in_millis: c.fade_in_millis,
        out_millis: c.fade_out_millis,
    });
    let graph = adjusted_graph(
        &snapshot,
        job.gain_centibels,
        trim.as_ref(),
        fades.as_ref(),
        job.controls.as_ref().and_then(|c| c.low_cut_hertz),
        job.controls.as_ref().and_then(|c| c.equalizer.as_ref()),
        job.controls.as_ref().and_then(|c| c.segments.as_deref()),
    )?;
    if job
        .controls
        .as_ref()
        .is_some_and(|c| c.identity_timeline != identity_timeline(&graph))
    {
        return Err(failure(
            "native timeline projection does not match the proposed graph",
        ));
    }
    if job.controls.as_ref().is_some_and(|c| c.segments.is_some()) {
        // New jobs carry a complete timeline. Verify its duration independently
        // of the renderer's evidence so a lost projection cannot publish an
        // identity render under the reviewed graph. Output resampling can round
        // the fractional final delivery frame by one; legacy jobs stay unchanged.
        let rate = job.profile.clone().unwrap_or_default().sample_rate;
        let frames =
            u128::from(graph.edit_timeline().output_duration_millis()) * u128::from(rate) / 1000;
        let frames = u64::try_from(frames)
            .map_err(|_| failure("proposed source timeline duration overflows delivery frames"))?;
        if evidence.frame_count.abs_diff(frames) > 1 {
            return Err(failure(
                "native duration does not match the proposed source timeline",
            ));
        }
    }
    if evidence.source_disclosure_comment != job.source_disclosure_comment {
        return Err(failure("native disclosure mismatch"));
    }
    let hash = check_audio(
        candidate,
        &evidence,
        &job.profile.clone().unwrap_or_default(),
    )?;
    if Instant::now() >= deadline {
        return Err(failure(
            "[render_cancelled] render deadline elapsed before publication",
        ));
    }
    if let Some(key) = &job.request_key {
        let pending = PendingExport {
            job: job.clone(),
            candidate_path: candidate.to_string_lossy().into_owned(),
            candidate_hash_blake3: hash,
            evidence,
        };
        session.catalog().with_transaction(|tx| {
            no_pending(tx)?;
            check_base(&stored_snapshot(tx, root(session)?)?.base, &job.base)?;
            store(tx, key, &job.request_hash, &pending_value(&pending))?;
            echo_catalog::set_editor_tool_pending_export(tx, Some(key))?;
            Ok::<_, SessionError>(())
        })?;
        Ok(publish(session, &pending, Some(deadline)))
    } else {
        fs::hard_link(candidate, &job.destination).map_err(failure)?;
        Ok(
            json!({"schema_version":1,"ok":true,"command":"preview","base":job.base,"proposed_graph_hash_blake3":digest(&graph)?,"gain_centibels":job.gain_centibels,"controls":job.controls,"output_path":job.destination,"output_hash_blake3":hash,"audio":evidence,"authored_revision_appended":false,"artifact_scope":"rebuildable_session_cache"}),
        )
    }
}
