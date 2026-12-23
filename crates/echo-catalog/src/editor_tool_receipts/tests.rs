use super::*;
#[test]
fn receipt_identity_and_mutation_roll_back_together() {
    let root = std::env::temp_dir().join(format!("echo-tool-receipt-{}", uuid::Uuid::now_v7()));
    let catalog = crate::open_catalog(&root.join("catalog.sqlite")).unwrap();
    let receipt = EditorToolReceipt {
        request_hash: "a".repeat(64),
        payload_json: "{\"ok\":true}".into(),
    };
    let result = catalog.with_transaction(|tx| {
        initialize_editor_tool_identity(tx, &uuid::Uuid::now_v7().to_string())?;
        store_editor_tool_receipt(tx, "key-1", &receipt)?;
        set_editor_tool_pending_export(tx, Some("key-1"))?;
        Err::<(), _>(invalid("injected rollback"))
    });
    assert!(result.is_err());
    catalog
        .with_transaction(|tx| {
            assert!(editor_tool_identity(tx)?.is_none());
            assert!(editor_tool_receipt(tx, "key-1")?.is_none());
            assert!(editor_tool_pending_export(tx)?.is_none());
            store_editor_tool_receipt(tx, "key-1", &receipt)?;
            assert!(
                store_editor_tool_receipt(
                    tx,
                    "key-1",
                    &EditorToolReceipt {
                        request_hash: "b".repeat(64),
                        ..receipt.clone()
                    }
                )
                .is_err()
            );
            assert!(store_editor_tool_receipt(tx, "../bad", &receipt).is_err());
            assert!(
                store_editor_tool_receipt(
                    tx,
                    "large",
                    &EditorToolReceipt {
                        payload_json: format!("\"{}\"", "x".repeat(MAX_RECEIPT_PAYLOAD_BYTES)),
                        ..receipt.clone()
                    }
                )
                .is_err()
            );
            assert_eq!(editor_tool_receipt(tx, "key-1")?, Some(receipt.clone()));
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    drop(catalog);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn handoff_pointer_rolls_back_and_scrub_is_exactly_namespaced() {
    let root = std::env::temp_dir().join(format!("echo-handoff-meta-{}", uuid::Uuid::now_v7()));
    let catalog = crate::open_catalog(&root.join("catalog.sqlite")).unwrap();
    let failed = catalog.with_transaction(|tx| {
        set_editor_tool_pending_handoff(tx, Some("handoff-1"))?;
        Err::<(), _>(invalid("injected rollback"))
    });
    assert!(failed.is_err());
    catalog
        .with_transaction(|tx| {
            assert!(editor_tool_pending_handoff(tx)?.is_none());
            assert!(set_editor_tool_pending_handoff(tx, Some("../bad")).is_err());
            initialize_editor_tool_identity(tx, &uuid::Uuid::now_v7().to_string())?;
            set_editor_tool_pending_handoff(tx, Some("handoff-1"))?;
            set_editor_tool_pending_export(tx, Some("export-1"))?;
            store_editor_tool_receipt(
                tx,
                "receipt",
                &EditorToolReceipt {
                    request_hash: "a".repeat(64),
                    payload_json: "{}".into(),
                },
            )?;
            for key in [
                "editorXtoolYv1/keep",
                "editor_tool_v10/keep",
                "editor_tool_v1",
                "independent_editor",
            ] {
                tx.execute(
                    "INSERT INTO catalog_meta(key,value) VALUES(?1,'preserved')",
                    [key],
                )?;
            }
            clear_editor_tool_metadata(tx)?;
            assert!(editor_tool_identity(tx)?.is_none());
            assert!(editor_tool_pending_handoff(tx)?.is_none());
            assert!(editor_tool_pending_export(tx)?.is_none());
            assert!(editor_tool_receipt(tx, "receipt")?.is_none());
            for key in [
                "editorXtoolYv1/keep",
                "editor_tool_v10/keep",
                "editor_tool_v1",
                "independent_editor",
            ] {
                assert_eq!(
                    tx.query_row("SELECT value FROM catalog_meta WHERE key=?1", [key], |r| {
                        r.get::<_, String>(0)
                    })?,
                    "preserved"
                );
            }
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    drop(catalog);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn project_input_identity_is_atomic_immutable_and_scrubbed_with_tool_authority() {
    let root = std::env::temp_dir().join(format!("echo-tool-origin-{}", uuid::Uuid::now_v7()));
    let catalog = crate::open_catalog(&root.join("catalog.sqlite")).unwrap();
    catalog
        .with_transaction(|tx| {
            crate::register_asset(
                tx,
                &crate::AssetRegistrationInput {
                    content_hash: echo_domain::ContentHash::new([1; 32]),
                    path: std::path::Path::new("media/a.wav"),
                    size_bytes: 1,
                    codec: None,
                    duration_millis: Some(100),
                    recorded_at_millis: None,
                    imported_at_millis: 1,
                },
            )?;
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    let id = uuid::Uuid::now_v7().to_string();
    let hash = "a".repeat(64);
    let result = catalog.with_transaction(|tx| {
        initialize_editor_tool_project(tx, &id, &hash)?;
        Err::<(), _>(invalid("injected rollback"))
    });
    assert!(result.is_err());
    catalog
        .with_transaction(|tx| {
            assert!(editor_tool_identity(tx)?.is_none());
            assert!(editor_tool_input_project_hash(tx)?.is_none());
            assert!(initialize_editor_tool_project(tx, &id, "invalid").is_err());
            initialize_editor_tool_project(tx, &id, &hash)?;
            assert_eq!(editor_tool_identity(tx)?, Some(id.clone()));
            assert_eq!(editor_tool_input_project_hash(tx)?, Some(hash.clone()));
            assert!(initialize_editor_tool_project(tx, &id, &"b".repeat(64)).is_err());
            assert_eq!(editor_tool_input_project_hash(tx)?, Some(hash.clone()));
            clear_editor_tool_metadata(tx)?;
            assert!(editor_tool_input_project_hash(tx)?.is_none());
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    drop(catalog);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn durable_receipt_bound_accepts_exact_limit_and_rejects_one_more_byte() {
    let root = std::env::temp_dir().join(format!("echo-receipt-bound-{}", uuid::Uuid::now_v7()));
    let catalog_path = root.join("catalog.sqlite");
    let catalog = crate::open_catalog(&catalog_path).unwrap();
    let receipt = EditorToolReceipt {
        request_hash: "a".repeat(64),
        payload_json: format!("\"{}\"", "x".repeat(MAX_RECEIPT_PAYLOAD_BYTES - 2)),
    };
    assert_eq!(receipt.payload_json.len(), MAX_RECEIPT_PAYLOAD_BYTES);
    catalog
        .with_transaction(|tx| {
            store_editor_tool_receipt(tx, "boundary", &receipt)?;
            let mut too_large = receipt.clone();
            too_large.payload_json.insert(1, 'x');
            assert_eq!(too_large.payload_json.len(), MAX_RECEIPT_PAYLOAD_BYTES + 1);
            assert!(store_editor_tool_receipt(tx, "boundary", &too_large).is_err());
            assert_eq!(editor_tool_receipt(tx, "boundary")?, Some(receipt.clone()));
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    drop(catalog);
    let reopened = crate::open_catalog(&catalog_path).unwrap();
    reopened
        .with_transaction(|tx| {
            assert_eq!(editor_tool_receipt(tx, "boundary")?, Some(receipt));
            Ok::<_, CatalogError>(())
        })
        .unwrap();
    drop(reopened);
    std::fs::remove_dir_all(root).unwrap();
}
