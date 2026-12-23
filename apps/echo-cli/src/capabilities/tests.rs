use super::*;
use clap::Parser;

#[test]
fn discovery_does_not_advertise_unchecked_ai_or_full_desktop_rendering() {
    let value = static_contract();
    assert_eq!(value["infer"]["state"], "not_probed");
    assert_eq!(value["infer"]["inference_job_created"], false);
    assert_eq!(value["full_desktop_parity"], false);
    assert_eq!(
        value["headless_editor"]["delivery"]["formats"]
            .as_array()
            .unwrap()
            .len(),
        6
    );
    assert_eq!(
        value["headless_editor"]["host_render"]["graph_scope"],
        "source_segments_plus_gain_trim_linear_fades_low_cut_equalizer"
    );
    assert!(
        crate::commands::Cli::try_parse_from([
            "wave-cli",
            "capabilities",
            "--endpoint",
            "http://127.0.0.1:1"
        ])
        .is_err()
    );
    assert!(
        crate::commands::Cli::try_parse_from([
            "wave-cli",
            "capabilities",
            "--check-infer",
            "--endpoint",
            "http://127.0.0.1:1"
        ])
        .is_ok()
    );
}

#[test]
fn absent_runtime_reports_unavailable_without_advertising_capability_readiness() {
    // A unique absent fixture path ensures no real consumer credential is read.
    let suffix = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let credential_path = std::env::temp_dir().join(format!(
        "wave-cli-absent-{}-{suffix}.token",
        std::process::id()
    ));
    assert!(!credential_path.exists());
    let mut value = static_contract();
    check_core(
        &mut value["infer"],
        InferRuntimeConfig {
            base_url: "http://127.0.0.1:1".into(),
            credential_path: credential_path.clone(),
        },
    );
    assert_eq!(value["infer"]["state"], "unavailable");
    assert_eq!(value["infer"]["capability_readiness"], "not_checked");
    assert_eq!(value["infer"]["inference_job_created"], false);
    assert!(value["infer"]["error"]["code"].is_string());
    assert!(!credential_path.exists());
}
