use super::*;
use crate::{AssetRegistrationInput, RegisterAsset};
use serde_json::json;
use std::path::Path;
#[test]
fn edited_output_receipt_retains_disclosure_and_is_read_only() {
    let root =
        std::env::temp_dir().join(format!("wave-audio-edit-receipt-{}", uuid::Uuid::new_v4()));
    let catalog = crate::open_catalog(&root.join("catalog.sqlite")).unwrap();
    catalog.with_transaction(|tx| -> Result<(),CatalogError> {
        let register=|byte,name|{
            let registered=crate::register_asset(tx,&AssetRegistrationInput{
                content_hash:ContentHash::new([byte;32]),path:Path::new(name),
                size_bytes:10000,codec:Some("pcm_f32le"),duration_millis:Some(3000),
                recorded_at_millis:None,imported_at_millis:0,
            }).unwrap();
            let RegisterAsset::Created(asset)=registered else{panic!("new asset expected")};
            asset
        };
        let original=register(1,"original.wav");let output=register(2,"edit.wav");
        let receipt=json!({"schema":"wave.audio-edit-source/1","kind":"denoise","role":"enhanced",
            "source_asset_id":original.id,"source_blake3":original.original.content_hash.to_string(),
            "output_blake3":output.original.content_hash.to_string(),"input_sha256":"f".repeat(64),"output_sha256":"a".repeat(64),
            "range":{"start_ms":0,"end_ms":3000},"geometry":{"sample_rate_hz":48000,"channels":2,"frames":144000},
            "disclosure_kinds":["ai_processed","ai_generated"],
            "runtime":{"job":{"id":"real-shape-job","app_id":"wave","intent":"audio.denoise","state":"succeeded","placement":"local",
                "capability_contract":"infer.audio.editing@20261224.1","constraints":{"placement":"local_only","offline_required":true,"fallback":"none","max_cost_usd":0.0}}}});
        let mut invalid=receipt.clone();invalid["geometry"]["frames"]=json!(123);
        assert!(record_audio_edit_receipt(tx,output.id,&invalid).is_err());
        invalid = receipt.clone();
        invalid["edge_transition"] = json!({"frames_per_edge": 720, "model_output_sha256": "b".repeat(64)});
        assert!(record_audio_edit_receipt(tx, output.id, &invalid).is_err());
        record_audio_edit_receipt(tx,output.id,&receipt)?;
        let summary=crate::asset_source_disclosure(tx,output.id)?;
        assert!(summary.has_ai_processed_source() && summary.has_generated_source());
        assert_eq!(summary.sources[0].audio_edit,Some(receipt));
        assert!(crate::record_source_disclosure(tx,output.id,0,&[],1).is_err());
        Ok(())
    }).unwrap();
    drop(catalog);
    let _ = std::fs::remove_dir_all(root);
}
