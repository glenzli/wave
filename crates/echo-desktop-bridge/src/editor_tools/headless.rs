//! Portable native renderer behind the existing strict tool service. A full
//! graph equality check prevents unsupported saved effects being dropped.
use super::{protocol::AudioEvidence, *};
use std::{fs, time::Instant};

pub(crate) fn capabilities() -> Value {
    let mut value = protocol::capabilities();
    value["host"] = json!("wave-cli");
    value["discovery_arguments"] = json!(["edit", "capabilities"]);
    value["session_lock_contract"] = json!({"version":"editor_host_os_lock_v1",
        "cooperating_hosts":["updated_qt_stdio","echo_cli"],
        "legacy_qt_concurrent_attach":"unsupported",
        "existing_legacy_qt_lock":"refused"});
    value["host_render"] = json!({"engine":"AudioExporter","gui_required":false,
        "infer_required":false,"graph_scope":"source_segments_plus_gain_trim_linear_fades_low_cut_equalizer",
        "unsupported_saved_graph":"unsupported_graph_without_render_or_revision_change",
        "full_desktop_parity":false});
    value
}
pub(crate) fn request(session: &LibrarySession, input: &str) -> String {
    // The shared service owns strict parsing, CAS and durable recovery. In
    // particular a prepared/completed export can replay without a new render.
    let response = super::request(session, input);
    let Ok(value) = serde_json::from_str::<Value>(&response) else {
        return response;
    };
    if value["ok"] == true && value["command"] == "capabilities" {
        return capabilities().to_string();
    }
    let Some(job) = value.get("internal_render_job") else {
        return response;
    };
    let rendered = serde_json::from_value::<RenderJob>(job.clone())
        .map_err(failure)
        .and_then(|job| render(session, &job));
    rendered
        .unwrap_or_else(|e| {
            let code = if e.message.contains("[unsupported_graph]") {
                "unsupported_graph"
            } else if e.message.contains("[render_cancelled]") {
                "render_cancelled"
            } else if e.message.contains("[encoder_unavailable]") {
                "encoder_unavailable"
            } else {
                "render_failed"
            };
            error(code, e.message)
        })
        .to_string()
}
fn render(session: &LibrarySession, job: &RenderJob) -> Result<Value> {
    let snapshot = verified_snapshot(session)?;
    check_base(&snapshot.base, &job.base)?;
    let controls = job
        .controls
        .as_ref()
        .ok_or_else(|| failure("missing native controls"))?;
    let duration = snapshot
        .asset
        .original
        .duration_millis
        .ok_or_else(|| failure("source duration unavailable"))?;
    let graph = adjusted_graph(
        &snapshot,
        job.gain_centibels,
        Some(&Trim {
            start_millis: controls.trim_start_millis,
            end_millis: controls.trim_end_millis,
        }),
        Some(&Fades {
            in_millis: controls.fade_in_millis,
            out_millis: controls.fade_out_millis,
        }),
        controls.low_cut_hertz,
        controls.equalizer.as_ref(),
        controls.segments.as_deref(),
    )?;
    let supported = AdjustmentGraph::identity(duration)
        .map_err(failure)?
        .with_gain_centibels(job.gain_centibels)
        .map_err(failure)?
        .with_source_edits(
            duration,
            controls.trim_start_millis,
            controls.trim_end_millis,
            controls.fade_in_millis,
            controls.fade_out_millis,
            Some(graph.edit_timeline().clone()),
        )
        .map_err(failure)?
        .with_tone_controls(duration, graph.low_cut_hertz(), graph.equalizer())
        .map_err(failure)?;
    if graph != supported || controls.identity_timeline != identity_timeline(&graph) {
        return Err(failure(
            "[unsupported_graph] headless rendering currently supports only source-ordered segments with gain, trim, linear global fades, low cut and six-band equalizer; other saved effects are preserved",
        ));
    }
    let profile = job.profile.clone().unwrap_or_default();
    let candidate = Path::new(&job.destination).with_file_name(format!(
        ".echo-tool-{}.{}",
        uuid::Uuid::new_v4(),
        profile.format.extension()
    ));
    let start = Instant::now();
    let segments = timeline::from_domain(graph.edit_timeline())
        .into_iter()
        .map(SourceSegment::native)
        .collect::<Vec<_>>();
    let native = echo_bridge::render::candidate_with_timeline(
        &snapshot.path,
        &candidate,
        echo_bridge::render::RenderControls {
            trim_start_millis: controls.trim_start_millis,
            trim_end_millis: controls.trim_end_millis,
            fade_in_millis: controls.fade_in_millis,
            fade_out_millis: controls.fade_out_millis,
            gain_centibels: job.gain_centibels,
            low_cut_hertz: graph.low_cut_hertz(),
            equalizer_enabled: graph.equalizer().enabled(),
            equalizer_bands: graph.equalizer().bands().map(|b| {
                echo_bridge::render::EqualizerBand {
                    enabled: b.enabled,
                    filter_kind: match b.filter_kind {
                        echo_domain::EqualizerFilterKind::Bell => 0,
                        echo_domain::EqualizerFilterKind::LowShelf => 1,
                        echo_domain::EqualizerFilterKind::HighShelf => 2,
                        echo_domain::EqualizerFilterKind::Notch => 3,
                    },
                    frequency_hertz: b.frequency_hertz,
                    q_hundredths: b.q_hundredths,
                    gain_centibels: b.gain_centibels,
                }
            }),
        },
        &profile.native(),
        &segments,
        &job.source_disclosure_comment,
        job.timeout_ms,
    )
    .map_err(|e| failure(e.message))?;
    let evidence = AudioEvidence {
        sample_rate: native.sample_rate,
        channel_count: native.channel_count,
        bit_depth: native.bit_depth,
        frame_count: native.frame_count,
        size_bytes: native.size_bytes,
        integrated_lufs: native.integrated_lufs,
        true_peak_dbtp: native.true_peak_dbtp,
        source_disclosure_comment: job.source_disclosure_comment.clone(),
    };
    let elapsed = u32::try_from(start.elapsed().as_millis()).unwrap_or(u32::MAX);
    let remaining = job.timeout_ms.saturating_sub(elapsed);
    let result = if remaining == 0 {
        Err(failure(
            "[render_cancelled] render deadline elapsed before publication",
        ))
    } else {
        publication::finish(
            session,
            &serde_json::to_string(job).map_err(failure)?,
            candidate
                .to_str()
                .ok_or_else(|| failure("candidate path must be UTF-8"))?,
            &serde_json::to_string(&evidence).map_err(failure)?,
            remaining,
        )
    };
    if !result.as_ref().is_ok_and(|v| v["retain_candidate"] == true) {
        let _ = fs::remove_file(candidate);
    }
    result
}
