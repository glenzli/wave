//! Explicit operator coverage and optional read-only Infer compatibility.
use echo_core::{InferRuntimeClient, InferRuntimeConfig};
use serde_json::{Value, json};

fn static_contract() -> Value {
    json!({"schema_version":1,"ok":true,"command":"capabilities","product":"wave-cli",
        "platform":{"os":std::env::consts::OS,"arch":std::env::consts::ARCH},
        "full_desktop_parity":false,
        "headless_editor":echo_desktop_bridge::headless_editor::capabilities(),
        "operator_commands":["init","import","list","probe","waveform","models","import-infer-credential",
            "transcribe","add-root","roots","scan","jobs","search","semantic-search","edit"],
        "coverage":{
            "probe_waveform":"available",
            "single_source_gain_trim_linear_fades":"available",
            "native_low_cut_six_band_equalizer":"available",
            "single_source_ordered_segments":"available",
            "saved_session_cas_receipts_reopen":"available",
            "single_source_project_import_handoff":"available",
            "wav_pcm24_48000_stereo_export":"available",
            "per_render_deadline":"available",
            "library_import_scan_jobs_search":"existing_operator_commands",
            "advanced_effect_render":"unsupported_graph",
            "multitrack_assembly":"not_exposed",
            "arbitrary_history_restore":"not_exposed",
            "batch_edit_export":"not_exposed",
            "additional_export_formats":"delivery_profiles_with_linked_encoder_discovery",
            "library_collections_materials_recipes":"not_exposed",
            "live_gui_drafts":"not_exposed",
            "asynchronous_job_cancellation":"not_exposed"},
        "infer":{"state":"not_probed","required_for_cpu_editing":false,
            "inference_job_created":false,"capability_readiness":"not_checked",
            "operations":["transcribe","semantic-search","scan_analysis"],
            "missing_runtime_policy":"explicit_error_no_fake_inference"}})
}

pub(crate) fn run(check_infer: bool, endpoint: Option<String>) -> anyhow::Result<()> {
    let mut result = static_contract();
    if check_infer {
        let infer = &mut result["infer"];
        match echo_core::infer_runtime_credential_path() {
            Ok(credential_path) => {
                check_core(
                    infer,
                    InferRuntimeConfig {
                        base_url: endpoint
                            .unwrap_or_else(super::transcribe::default_runtime_endpoint),
                        credential_path,
                    },
                );
            }
            Err(_) => {
                infer["state"] = json!("unavailable");
                infer["error"] =
                    json!({"code":"credential_location_unavailable","retryable":false});
            }
        }
    }
    println!("{result}");
    Ok(())
}

fn check_core(infer: &mut Value, config: InferRuntimeConfig) {
    match InferRuntimeClient::new(config).contract_version() {
        Ok(version) => {
            infer["state"] = json!("core_compatible");
            infer["core_contract"] = json!(version);
        }
        Err(error) => {
            infer["state"] = json!("unavailable");
            infer["error"] = json!({"code":error.code,"http_status":error.http_status,"retryable":error.retryable()});
        }
    }
}

#[cfg(test)]
mod tests;
