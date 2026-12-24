//! The background job worker pool.
//!
//! Workers claim persisted jobs one at a time, dispatch by kind, and commit
//! state transitions with the catalog. Recovery resets interrupted jobs on
//! startup, so a crash never loses work.

use std::{
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    thread,
    time::{Duration, UNIX_EPOCH},
};

use echo_catalog::{
    AssetLookup, Catalog, ClaimedJob, FileJobPayload, InferenceRunState, JobKind,
    ScanRootJobPayload, UpsertInferenceRun, claim_next_job, complete_job, enqueue_job, fail_job,
    find_by_content_hash, find_by_id, recover_interrupted_jobs, upsert_inference_run,
    upsert_journal,
};

use crate::{
    analysis_queue, audio_semantic_search,
    error::{CoreError, CoreErrorKind},
    metadata_queue, scanner, semantic_search,
};

/// Worker configuration shared by every job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkerConfig {
    pub cache_root: PathBuf,
    pub infer_runtime: crate::InferRuntimeConfig,
}

/// The worker pool handle. Dropping it stops and joins all background threads,
/// waiting for in-flight jobs just like [`Self::stop`].
#[derive(Debug)]
pub struct WorkerPool {
    stop: Arc<AtomicBool>,
    state_revision: Arc<AtomicU64>,
    handles: Vec<thread::JoinHandle<()>>,
}

impl WorkerPool {
    /// Spawns `worker_count` workers over `catalog`, after resetting
    /// interrupted jobs.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError`] when the recovery pass fails.
    pub fn start(
        catalog: &Arc<Catalog>,
        config: &WorkerConfig,
        worker_count: usize,
    ) -> Result<Self, CoreError> {
        if worker_count == 0 {
            return Err(CoreError::new(
                CoreErrorKind::Other,
                "a worker pool requires at least one worker",
            ));
        }
        let now = crate::util::now_millis();
        catalog
            .with_transaction(|transaction| recover_interrupted_jobs(transaction, now))
            .map_err(CoreError::from)?;
        metadata_queue::enqueue_missing_source_metadata(catalog, now)?;
        analysis_queue::enqueue_missing_transcriptions(catalog, now)?;
        analysis_queue::settle_empty_transcript_alignments(catalog, now)?;
        analysis_queue::enqueue_missing_audio_events(catalog, now)?;
        analysis_queue::enqueue_missing_alignments(catalog, now)?;
        analysis_queue::enqueue_missing_contextual(catalog, now)?;
        semantic_search::enqueue_missing_documents(catalog, now)?;
        audio_semantic_search::enqueue_missing_documents(catalog, now)?;

        let stop = Arc::new(AtomicBool::new(false));
        let state_revision = Arc::new(AtomicU64::new(1));
        // Own started threads immediately so a later spawn failure also shuts them down.
        let mut pool = Self {
            stop: Arc::clone(&stop),
            state_revision: Arc::clone(&state_revision),
            handles: Vec::new(),
        };
        for _ in 0..worker_count {
            let catalog = Arc::clone(catalog);
            let config = config.clone();
            let stop = stop.clone();
            let state_revision = Arc::clone(&state_revision);
            pool.handles.push(thread::spawn(move || {
                worker_loop(&catalog, &config, &stop, &state_revision);
            }));
        }
        pool.handles.push(crate::analysis_recovery::spawn(
            Arc::clone(catalog),
            config.infer_runtime.clone(),
            Arc::clone(&stop),
        ));
        Ok(pool)
    }

    /// Monotonic process-local identity for durable worker state transitions.
    ///
    /// Presentation layers may poll this scalar and reload their authoritative
    /// Catalog projection only after it changes. It is intentionally not a
    /// persisted job identity and resets when the worker pool restarts.
    #[must_use]
    pub fn state_revision(&self) -> u64 {
        self.state_revision.load(Ordering::Acquire)
    }

    /// Stops the pool, waiting for in-flight jobs.
    pub fn stop(self) {
        drop(self);
    }
}

impl Drop for WorkerPool {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        for handle in self.handles.drain(..) {
            let _ = handle.join();
        }
    }
}

fn worker_loop(
    catalog: &Catalog,
    config: &WorkerConfig,
    stop: &AtomicBool,
    state_revision: &AtomicU64,
) {
    while !stop.load(Ordering::Acquire) {
        let claimed = catalog
            .with_transaction(|transaction| claim_next_job(transaction, crate::util::now_millis()))
            .ok()
            .flatten();
        let Some(job) = claimed else {
            thread::sleep(Duration::from_millis(200));
            continue;
        };
        state_revision.fetch_add(1, Ordering::AcqRel);
        let result = dispatch(catalog, config, &job);
        let now = crate::util::now_millis();
        match result {
            Ok(()) => {
                let _ =
                    catalog.with_transaction(|transaction| complete_job(transaction, &job.id, now));
            }
            Err(error) => {
                let _ = catalog.with_transaction(|transaction| {
                    fail_job(transaction, &job.id, &error.to_string(), now)
                });
            }
        }
        state_revision.fetch_add(1, Ordering::AcqRel);
    }
}

fn dispatch(catalog: &Catalog, config: &WorkerConfig, job: &ClaimedJob) -> Result<(), CoreError> {
    match job.kind {
        JobKind::ScanRoot => {
            let payload = ScanRootJobPayload::decode(&job.payload)?;
            scanner::scan_root(catalog, &payload.root, crate::util::now_millis())?;
            metadata_queue::enqueue_missing_source_metadata(catalog, crate::util::now_millis())?;
            analysis_queue::enqueue_missing_transcriptions(catalog, crate::util::now_millis())?;
            analysis_queue::enqueue_missing_audio_events(catalog, crate::util::now_millis())?;
            analysis_queue::enqueue_missing_alignments(catalog, crate::util::now_millis())?;
            analysis_queue::enqueue_missing_contextual(catalog, crate::util::now_millis())?;
            semantic_search::enqueue_missing_documents(catalog, crate::util::now_millis())?;
            audio_semantic_search::enqueue_missing_documents(catalog, crate::util::now_millis())?;
            Ok(())
        }
        JobKind::ImportFile => {
            let payload = FileJobPayload::decode(&job.payload)?;
            import_file(catalog, config, &payload.path)?;
            Ok(())
        }
        JobKind::ImportMaterial => {
            let request: echo_catalog::MaterialImportPayload =
                serde_json::from_value(job.payload.clone())
                    .map_err(|error| CoreError::new(CoreErrorKind::Other, error.to_string()))?;
            crate::material_import::import_material(catalog, &request)
        }
        JobKind::ExtractMetadata => {
            let asset_id = asset_id_of(&job.payload)?;
            let source = source_path_of(catalog, &asset_id)?;
            let probe = echo_bridge::probe(&source).map_err(|error| {
                CoreError::new(CoreErrorKind::AudioEngineRejected, error.message)
            })?;
            catalog.with_transaction(|transaction| {
                echo_catalog::record_source_metadata(
                    transaction,
                    asset_id,
                    &echo_catalog::SourceMetadata {
                        container_format: probe.container_format,
                        sample_rate: probe.sample_rate,
                        channel_count: probe.channel_count,
                        entries: probe
                            .metadata
                            .into_iter()
                            .map(|entry| echo_catalog::SourceMetadataEntry {
                                key: entry.key,
                                value: entry.value,
                            })
                            .collect(),
                    },
                    (probe.recorded_at_millis > 0).then_some(probe.recorded_at_millis),
                )
                .map_err(CoreError::from)
            })
        }
        JobKind::AnalyzeWaveform => {
            let asset_id = asset_id_of(&job.payload)?;
            let source = source_path_of(catalog, &asset_id)?;
            crate::waveform_artifact::load_or_build_waveform(
                catalog,
                asset_id,
                &source,
                &config.cache_root,
                8,
            )
            .map(|_| ())
        }
        JobKind::Transcribe
        | JobKind::DetectAudioEvents
        | JobKind::Align
        | JobKind::Contextual
        | JobKind::EmbedText
        | JobKind::EmbedAudio => dispatch_analysis(catalog, config, job),
    }
}

fn dispatch_analysis(
    catalog: &Catalog,
    config: &WorkerConfig,
    job: &ClaimedJob,
) -> Result<(), CoreError> {
    match job.kind {
        JobKind::Transcribe => dispatch_transcription(catalog, config, job),
        JobKind::DetectAudioEvents => crate::sound_event_workflow::dispatch(
            catalog,
            &config.cache_root,
            job,
            &crate::InferRuntimeClient::new(config.infer_runtime.clone()),
        ),
        JobKind::Align => dispatch_alignment(catalog, config, job),
        JobKind::Contextual => dispatch_contextual(catalog, config, job),
        JobKind::EmbedText => semantic_search::dispatch_document(catalog, config, job),
        JobKind::EmbedAudio => audio_semantic_search::dispatch_document(catalog, config, job),
        JobKind::ScanRoot
        | JobKind::ImportFile
        | JobKind::ImportMaterial
        | JobKind::ExtractMetadata
        | JobKind::AnalyzeWaveform => unreachable!("structural jobs use dispatch"),
    }
}

fn dispatch_transcription(
    catalog: &Catalog,
    config: &WorkerConfig,
    job: &ClaimedJob,
) -> Result<(), CoreError> {
    let asset_id = asset_id_of(&job.payload)?;
    let asset = asset_of(catalog, &asset_id)?;
    record_inference_submitting(catalog, job, asset_id, crate::TRANSCRIPTION_INTENT)?;
    if crate::long_audio::requires_segmentation(&asset) {
        return crate::long_audio::dispatch_long_audio(catalog, config, job, &asset);
    }
    let source = asset.original.path;
    let client = crate::InferRuntimeClient::new(config.infer_runtime.clone());
    let payload = match client.transcribe(&source, &crate::TranscriptionIntent::default()) {
        Ok(payload) => payload,
        Err(error) => {
            record_inference_failure(catalog, job, asset_id, crate::TRANSCRIPTION_INTENT, &error)?;
            return Err(error.into());
        }
    };
    let provenance = payload.runtime.as_ref().ok_or_else(|| {
        CoreError::new(
            CoreErrorKind::InferenceRejected,
            "Runtime transcript lacks accepted Job provenance",
        )
    })?;
    record_inference_success(catalog, job, asset_id, provenance)?;
    crate::record_runtime_transcript(catalog, asset_id, &payload)?;
    catalog.with_transaction(|transaction| {
        if payload.text.trim().is_empty() {
            analysis_queue::enqueue_audio_events(transaction, asset_id, crate::util::now_millis())
                .map_err(CoreError::from)?;
            analysis_queue::enqueue_audio_embedding(
                transaction,
                asset_id,
                crate::util::now_millis(),
            )
            .map_err(CoreError::from)
        } else {
            analysis_queue::enqueue_alignment(transaction, asset_id, crate::util::now_millis())
                .map_err(CoreError::from)
        }
    })?;
    Ok(())
}

fn dispatch_alignment(
    catalog: &Catalog,
    config: &WorkerConfig,
    job: &ClaimedJob,
) -> Result<(), CoreError> {
    let asset_id = asset_id_of(&job.payload)?;
    let source = source_path_of(catalog, &asset_id)?;
    let transcript = newest_transcript(catalog, asset_id)?;
    record_inference_submitting(catalog, job, asset_id, crate::ALIGNMENT_INTENT)?;
    let client = crate::InferRuntimeClient::new(config.infer_runtime.clone());
    let intent = crate::AlignmentIntent {
        language: transcript.language.clone(),
        ..crate::AlignmentIntent::default()
    };
    let payload = match client.align(&source, &transcript.text, &intent) {
        Ok(payload) => payload,
        Err(error) => {
            record_inference_failure(catalog, job, asset_id, crate::ALIGNMENT_INTENT, &error)?;
            return Err(error.into());
        }
    };
    record_inference_success(catalog, job, asset_id, &payload.runtime)?;
    crate::record_alignment(catalog, asset_id, &payload)?;
    catalog.with_transaction(|transaction| {
        analysis_queue::enqueue_contextual(transaction, asset_id, crate::util::now_millis())
            .map_err(CoreError::from)
    })
}

fn dispatch_contextual(
    catalog: &Catalog,
    config: &WorkerConfig,
    job: &ClaimedJob,
) -> Result<(), CoreError> {
    let asset_id = asset_id_of(&job.payload)?;
    let transcript = newest_transcript(catalog, asset_id)?;
    record_inference_submitting(catalog, job, asset_id, crate::CONTEXTUAL_INTENT)?;
    let client = crate::InferRuntimeClient::new(config.infer_runtime.clone());
    let response = match client.contextualize(&transcript.text, &crate::ContextualIntent::default())
    {
        Ok(response) => response,
        Err(error) => {
            record_inference_failure(catalog, job, asset_id, crate::CONTEXTUAL_INTENT, &error)?;
            return Err(error.into());
        }
    };
    let payload = match crate::contextual::decode_contextual_output(
        &response.output_text,
        &transcript.text,
    ) {
        Ok(payload) => payload,
        Err(error) => {
            record_inference_ingestion_failure(
                catalog,
                job,
                asset_id,
                &response.runtime,
                error.code,
            )?;
            return Err(CoreError::new(
                CoreErrorKind::InferenceRejected,
                error.to_string(),
            ));
        }
    };
    record_inference_success(catalog, job, asset_id, &response.runtime)?;
    crate::record_contextual(catalog, asset_id, &payload, &response.runtime)?;
    semantic_search::enqueue_current_document(catalog, asset_id, crate::util::now_millis())
}

/// Imports one discovered file: hash, relink or register, probe, journal.
fn import_file(catalog: &Catalog, _config: &WorkerConfig, path: &Path) -> Result<(), CoreError> {
    let content_hash = crate::import::hash_file(path)?;
    let size = std::fs::metadata(path)
        .map_err(|error| {
            CoreError::new(
                CoreErrorKind::SourceUnavailable,
                format!("cannot stat {}: {error}", path.display()),
            )
        })?
        .len();
    let mtime = std::fs::metadata(path)
        .and_then(|metadata| metadata.modified())
        .ok()
        .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |duration| {
            i64::try_from(duration.as_millis()).unwrap_or(i64::MAX)
        });
    let now = crate::util::now_millis();
    let hash_text = content_hash.to_string();
    let path_text = path.to_string_lossy().into_owned();

    // Probe outside the transaction: the audio engine must never block the
    // catalog mutex. A rejected source still imports without metadata.
    let probe = echo_bridge::probe(path)
        .ok()
        .filter(|result| result.has_audio);

    catalog.with_transaction(|transaction| {
        // Relink: a previously missing asset with this hash comes back.
        let relinked = echo_catalog::relink_asset_by_hash(transaction, &hash_text, path)?;
        if !relinked {
            let existing = find_by_content_hash(transaction, content_hash)?;
            if matches!(existing, AssetLookup::NotFound) {
                echo_catalog::register_asset(
                    transaction,
                    &echo_catalog::AssetRegistrationInput {
                        content_hash,
                        path,
                        size_bytes: size,
                        codec: probe.as_ref().map(|p| p.codec_name.as_str()),
                        duration_millis: probe
                            .as_ref()
                            .filter(|p| p.duration_millis > 0)
                            .map(|p| p.duration_millis),
                        recorded_at_millis: probe
                            .as_ref()
                            .filter(|p| p.recorded_at_millis > 0)
                            .map(|p| p.recorded_at_millis),
                        imported_at_millis: now,
                    },
                )?;
                let asset = find_by_content_hash(transaction, content_hash)?;
                if let AssetLookup::Found(asset) = asset {
                    if let Some(probe) = &probe {
                        echo_catalog::record_source_metadata(
                            transaction,
                            asset.id,
                            &echo_catalog::SourceMetadata {
                                container_format: probe.container_format.clone(),
                                sample_rate: probe.sample_rate,
                                channel_count: probe.channel_count,
                                entries: probe
                                    .metadata
                                    .iter()
                                    .map(|entry| echo_catalog::SourceMetadataEntry {
                                        key: entry.key.clone(),
                                        value: entry.value.clone(),
                                    })
                                    .collect(),
                            },
                            (probe.recorded_at_millis > 0).then_some(probe.recorded_at_millis),
                        )?;
                    }
                    // Import remains model-independent: it only persists
                    // derivation intents. Structural waveform work is claimed
                    // before progressive ASR by the queue policy.
                    enqueue_job(
                        transaction,
                        &format!("waveform-{}", asset.id),
                        JobKind::AnalyzeWaveform,
                        &asset_id_payload(&asset.id),
                        now,
                    )?;
                    analysis_queue::enqueue_transcription(transaction, asset.id, now)?;
                }
            }
        }
        upsert_journal(transaction, &path_text, size, mtime, &hash_text)?;
        Ok(())
    })
}

fn asset_id_of(payload: &serde_json::Value) -> Result<echo_domain::AssetId, CoreError> {
    let id = payload
        .get("asset_id")
        .and_then(serde_json::Value::as_str)
        .ok_or_else(|| CoreError::new(CoreErrorKind::Other, "job payload lacks asset_id"))?;
    id.parse::<echo_domain::AssetId>()
        .map_err(|error| CoreError::new(CoreErrorKind::Other, format!("bad asset id: {error}")))
}

fn asset_id_payload(id: &echo_domain::AssetId) -> serde_json::Value {
    serde_json::json!({ "asset_id": id.to_string() })
}

fn source_path_of(
    catalog: &Catalog,
    asset_id: &echo_domain::AssetId,
) -> Result<PathBuf, CoreError> {
    catalog.with_transaction(|transaction| match find_by_id(transaction, *asset_id) {
        Ok(AssetLookup::Found(asset)) => Ok(asset.original.path),
        Ok(AssetLookup::NotFound) => Err(CoreError::new(
            CoreErrorKind::Other,
            format!("asset {asset_id} not found"),
        )),
        Err(error) => Err(CoreError::from(error)),
    })
}

fn asset_of(
    catalog: &Catalog,
    asset_id: &echo_domain::AssetId,
) -> Result<echo_domain::AudioAsset, CoreError> {
    catalog.with_transaction(|transaction| match find_by_id(transaction, *asset_id) {
        Ok(AssetLookup::Found(asset)) => Ok(asset),
        Ok(AssetLookup::NotFound) => Err(CoreError::new(
            CoreErrorKind::Other,
            format!("asset {asset_id} not found"),
        )),
        Err(error) => Err(CoreError::from(error)),
    })
}

fn newest_transcript(
    catalog: &Catalog,
    asset_id: echo_domain::AssetId,
) -> Result<crate::TranscriptPayload, CoreError> {
    let records = catalog.with_transaction(|transaction| {
        echo_catalog::query_analysis(transaction, asset_id)
            .map_err(|error| CoreError::new(CoreErrorKind::Other, error.to_string()))
    })?;
    records
        .iter()
        .find(|record| record.kind == echo_domain::AnalysisKind::Transcript)
        .and_then(|record| serde_json::from_value(record.value.clone()).ok())
        .ok_or_else(|| {
            CoreError::new(
                CoreErrorKind::InferenceRejected,
                "alignment requires transcript evidence",
            )
        })
}

pub(crate) fn record_inference_submitting(
    catalog: &Catalog,
    job: &ClaimedJob,
    asset_id: echo_domain::AssetId,
    intent: &str,
) -> Result<(), CoreError> {
    catalog
        .with_transaction(|transaction| {
            upsert_inference_run(
                transaction,
                &UpsertInferenceRun {
                    local_job_id: &job.id,
                    asset_id,
                    intent,
                    runtime_job_id: None,
                    contract_version: crate::EXPECTED_CONTRACT_VERSION,
                    state: InferenceRunState::Submitting,
                    http_status: None,
                    error_code: None,
                    snapshot: None,
                    updated_at_millis: crate::util::now_millis(),
                },
            )
        })
        .map_err(CoreError::from)
}

pub(crate) fn record_inference_success(
    catalog: &Catalog,
    job: &ClaimedJob,
    asset_id: echo_domain::AssetId,
    provenance: &crate::RuntimeProvenance,
) -> Result<(), CoreError> {
    let snapshot = serde_json::to_value(&provenance.job).map_err(|error| {
        CoreError::new(
            CoreErrorKind::Other,
            format!("cannot encode Runtime provenance: {error}"),
        )
    })?;
    catalog
        .with_transaction(|transaction| {
            upsert_inference_run(
                transaction,
                &UpsertInferenceRun {
                    local_job_id: &job.id,
                    asset_id,
                    intent: &provenance.job.intent,
                    runtime_job_id: Some(&provenance.job.id),
                    contract_version: &provenance.contract_version,
                    state: InferenceRunState::Succeeded,
                    http_status: Some(200),
                    error_code: None,
                    snapshot: Some(&snapshot),
                    updated_at_millis: crate::util::now_millis(),
                },
            )
        })
        .map_err(CoreError::from)
}

pub(crate) fn record_inference_failure(
    catalog: &Catalog,
    job: &ClaimedJob,
    asset_id: echo_domain::AssetId,
    intent: &str,
    error: &crate::InferRuntimeError,
) -> Result<(), CoreError> {
    let state = match error.kind {
        crate::InferRuntimeErrorKind::Cancelled => InferenceRunState::Cancelled,
        crate::InferRuntimeErrorKind::Deadline => InferenceRunState::Expired,
        _ => InferenceRunState::Failed,
    };
    catalog
        .with_transaction(|transaction| {
            upsert_inference_run(
                transaction,
                &UpsertInferenceRun {
                    local_job_id: &job.id,
                    asset_id,
                    intent,
                    runtime_job_id: None,
                    contract_version: crate::EXPECTED_CONTRACT_VERSION,
                    state,
                    http_status: error.http_status,
                    error_code: Some(&error.code),
                    snapshot: None,
                    updated_at_millis: crate::util::now_millis(),
                },
            )
        })
        .map_err(CoreError::from)
}

fn record_inference_ingestion_failure(
    catalog: &Catalog,
    job: &ClaimedJob,
    asset_id: echo_domain::AssetId,
    provenance: &crate::RuntimeProvenance,
    validation_code: &str,
) -> Result<(), CoreError> {
    let snapshot = serde_json::to_value(&provenance.job).map_err(|error| {
        CoreError::new(
            CoreErrorKind::Other,
            format!("cannot encode Runtime provenance: {error}"),
        )
    })?;
    let error_code = format!("contextual_{validation_code}");
    catalog
        .with_transaction(|transaction| {
            upsert_inference_run(
                transaction,
                &UpsertInferenceRun {
                    local_job_id: &job.id,
                    asset_id,
                    intent: &provenance.job.intent,
                    runtime_job_id: Some(&provenance.job.id),
                    contract_version: &provenance.contract_version,
                    state: InferenceRunState::Failed,
                    http_status: Some(200),
                    error_code: Some(&error_code),
                    snapshot: Some(&snapshot),
                    updated_at_millis: crate::util::now_millis(),
                },
            )
        })
        .map_err(CoreError::from)
}

#[cfg(test)]
mod tests;
