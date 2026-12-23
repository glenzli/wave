use super::*;
use crate::{AssetRegistrationInput, RegisterAsset, open_catalog};
use echo_domain::{ContentHash, SourceDisclosureKind};
use std::{fs, path::Path};
#[test]
fn handoff_declaration_is_bound_to_exact_audio_and_cannot_be_cleared() {
    let root = std::env::temp_dir().join(format!("wave-vox-source-{}", uuid::Uuid::new_v4()));
    let catalog = open_catalog(&root.join("catalog.sqlite")).unwrap();
    let hash = ContentHash::new([44; 32]);
    catalog
        .with_transaction(|tx| {
            let id = match crate::register_asset(
                tx,
                &AssetRegistrationInput {
                    content_hash: hash,
                    path: Path::new("media/voice.wav"),
                    size_bytes: 1000,
                    codec: Some("pcm_s16le"),
                    duration_millis: Some(1000),
                    recorded_at_millis: None,
                    imported_at_millis: 1,
                },
            )? {
                RegisterAsset::Created(a) | RegisterAsset::Existed(a) => a.id,
            };
            let mut manifest = json!({"schema":"vox.echo-dubbing-result/1","origin":"ai_generated",
            "audio_blake3":hash.to_string(),"duration_ms":999,"request_id":uuid::Uuid::new_v4()});
            let digest = "1".repeat(64);
            assert!(record_vox_source(tx, id, &digest, &manifest).is_err());
            manifest["duration_ms"] = json!(1000);
            record_vox_source(tx, id, &digest, &manifest)?;
            let summary = crate::asset_source_disclosure(tx, id)?;
            assert_eq!(
                summary.sources[0].origin,
                crate::SourceDisclosureOrigin::VoxHandoff
            );
            assert_eq!(
                summary.sources[0].vox_handoff.as_ref().unwrap()["manifest"],
                manifest
            );
            assert_eq!(
                summary.sources[0].spans[0].kind,
                SourceDisclosureKind::AiGenerated
            );
            assert!(crate::record_source_disclosure(tx, id, 0, &[], 2).is_err());
            assert!(summary.has_generated_source());
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    drop(catalog);
    fs::remove_dir_all(root).unwrap();
}
