use echo_cache::{BlobRole, blob_path, open_blob_store, put_blob};

use super::*;

#[test]
fn waveform_reader_rejects_incompatible_payload_shape() {
    let root = std::env::temp_dir().join(format!("echo-waveform-read-{}", std::process::id()));
    let store = open_blob_store(&root).expect("store opens");
    let malformed = WaveformArtifactPayload {
        schema: WAVEFORM_ARTIFACT_SCHEMA,
        canonical_sample_rate: 48_000,
        levels: vec![WaveformArtifactLevel {
            samples_per_bucket: 256,
            mins: vec![-0.5],
            maxs: Vec::new(),
        }],
    };
    let bytes = serde_json::to_vec(&malformed).expect("encodes");
    let (blob, _) = put_blob(&store, BlobRole::WaveformPyramid, &bytes).expect("stores");
    let error = read_waveform_payload(&root, blob.content_hash, blob.size_bytes)
        .expect_err("shape rejected");
    assert_eq!(error.kind, CoreErrorKind::Other);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn waveform_reader_quarantines_corrupt_content_before_rebuild() {
    let root = std::env::temp_dir().join(format!("echo-waveform-corrupt-{}", std::process::id()));
    let store = open_blob_store(&root).expect("store opens");
    let payload = WaveformArtifactPayload {
        schema: WAVEFORM_ARTIFACT_SCHEMA,
        canonical_sample_rate: 48_000,
        levels: Vec::new(),
    };
    let bytes = serde_json::to_vec(&payload).expect("encodes");
    let (blob, _) = put_blob(&store, BlobRole::WaveformPyramid, &bytes).expect("stores");
    let canonical = blob_path(&root, &blob.content_hash);
    std::fs::write(&canonical, b"corrupt").expect("corrupts fixture");
    let _ = read_waveform_payload(&root, blob.content_hash, blob.size_bytes)
        .expect_err("corruption rejected");
    assert!(
        !canonical.exists(),
        "corrupt canonical blob was quarantined"
    );
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn a_prepared_waveform_can_be_read_before_and_after_cache_publication() {
    use echo_catalog::{AssetRegistrationInput, RegisterAsset, open_catalog, register_asset};

    let root = std::env::temp_dir().join(format!("echo-waveform-staged-{}", std::process::id()));
    let source = root.join("source-not-needed-after-publication.wav");
    let cache = root.join("cache");
    let catalog = open_catalog(&root.join("catalog.sqlite")).expect("catalog opens");
    let asset = catalog
        .with_transaction(|transaction| {
            register_asset(
                transaction,
                &AssetRegistrationInput {
                    content_hash: ContentHash::new([3; 32]),
                    path: &source,
                    size_bytes: 1,
                    codec: None,
                    duration_millis: None,
                    recorded_at_millis: None,
                    imported_at_millis: 1,
                },
            )
        })
        .expect("register asset");
    let (RegisterAsset::Created(asset) | RegisterAsset::Existed(asset)) = asset;
    let prepared = PreparedAssetWaveform {
        payload: WaveformArtifactPayload {
            schema: WAVEFORM_ARTIFACT_SCHEMA,
            canonical_sample_rate: 48_000,
            levels: vec![WaveformArtifactLevel {
                samples_per_bucket: 480,
                mins: vec![-0.75, -0.4],
                maxs: vec![0.5, 0.1],
            }],
        },
        unpublished_asset: Some(asset.id),
    };
    assert_eq!(prepared.payload().levels[0].mins, vec![-0.75, -0.4]);
    assert!(!cache.exists());
    prepared.publish(&catalog, &cache).expect("publish peaks");
    let cached = prepare_asset_waveform(&catalog, asset.id, &source, &cache, 8)
        .expect("reuse published peaks without reading the original");
    assert!(cached.unpublished_asset.is_none());
    assert_eq!(
        serde_json::to_vec(prepared.payload()).expect("encode decoded peaks"),
        serde_json::to_vec(cached.payload()).expect("encode cached peaks")
    );
    drop(catalog);
    let _ = std::fs::remove_dir_all(root);
}
