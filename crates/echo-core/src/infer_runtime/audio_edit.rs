//! Actual local Runtime editing of a bounded, sample-aligned WAV input.
//! The SDK validates source geometry, returned bytes and authenticated Job.
use super::{InferRuntimeConfig, InferRuntimeError, RuntimeProvenance};
use infer_runtime_client::{AudioEditArtifact, AudioEditGeometry, AudioEditKind};
use std::path::Path;

#[derive(Debug)]
pub struct AudioEditExecution {
    pub input_sha256: String,
    pub geometry: AudioEditGeometry,
    pub artifacts: Vec<AudioEditArtifact>,
    pub runtime: RuntimeProvenance,
}

/// Runs a Wave-scoped offline model against the exact prepared selection.
/// # Errors
/// Rejects malformed, remote or incorrectly attributed execution evidence.
pub fn edit_audio_selection(
    selection: &Path,
    kind: &str,
    config: InferRuntimeConfig,
) -> Result<AudioEditExecution, InferRuntimeError> {
    let kind = match kind {
        "denoise" => AudioEditKind::Denoise,
        "restore" => AudioEditKind::Restore,
        "separate_vocals" => AudioEditKind::SeparateVocals,
        _ => return Err(super::rejected("unsupported_audio_edit")),
    };
    let client = super::build_sdk_client(config)?;
    let constraints = super::default_background_constraints();
    let response = super::SdkTransport::run(async {
        client.edit_audio_file(selection, kind, &constraints).await
    })?;
    let job = super::validate_succeeded_job(
        response.job,
        kind.intent(),
        "infer.audio.editing@20261224.1",
    )?;
    super::validate_local_only_job(&job, "inconsistent_audio_edit_constraints")?;
    Ok(AudioEditExecution {
        input_sha256: response.source.sha256,
        geometry: response.source.geometry,
        artifacts: response.artifacts,
        runtime: RuntimeProvenance {
            contract_version: super::EXPECTED_CONTRACT_VERSION.into(),
            job,
        },
    })
}
