use rusqlite::Connection;

use super::{CatalogError, PRE_MIXER_SCHEMA_VERSION, SCHEMA_IDENTITY, SCHEMA_VERSION};
use crate::open_catalog;

#[test]
fn upgrading_eight_track_catalog_preserves_revisions_and_exports() {
    let root = std::env::temp_dir().join(format!("wave-mixer-migration-{}", uuid::Uuid::now_v7()));
    let path = root.join("catalog.sqlite");
    drop(open_catalog(&path).expect("initialize catalog"));
    let connection = Connection::open(&path).expect("open legacy fixture");
    connection
        .pragma_update(None, "foreign_keys", false)
        .expect("restore the old revision table");
    let legacy_table = assembly_revision_table!("sound_assembly_revisions_legacy").replace(
        "track_count BETWEEN 1 AND 32",
        "track_count BETWEEN 1 AND 8",
    );
    connection
        .execute_batch(&legacy_table)
        .expect("create the eight-track table");
    connection
        .execute_batch(
            "DROP TABLE sound_assembly_revisions;
             ALTER TABLE sound_assembly_revisions_legacy RENAME TO sound_assembly_revisions;
             CREATE INDEX sound_assembly_revisions_latest
                 ON sound_assembly_revisions (assembly_id, revision_number DESC);
             INSERT INTO sound_assemblies (id, created_at_millis, updated_at_millis)
                 VALUES ('mix', 1, 2);
             INSERT INTO sound_assembly_revisions VALUES (17, 'mix', 1, 'Saved mix',
                 '{\"legacy\":true}', 900, 8, 8, 2);
             UPDATE sqlite_sequence SET seq = 31 WHERE name = 'sound_assembly_revisions';
             INSERT INTO sound_assembly_exports VALUES (3, 'mix', 17, '/legacy/mix.wav',
                 'wav_pcm24', 48000, 2, 24, 43200, 'content', 259200, -24, -6, '{}', 3);",
        )
        .expect("write prior revision and export");
    connection
        .execute(
            "UPDATE catalog_meta SET value = ?1 WHERE key = 'schema_version'",
            [PRE_MIXER_SCHEMA_VERSION.to_string()],
        )
        .expect("set predecessor version");
    drop(connection);

    let catalog = open_catalog(&path).expect("upgrade old mixer catalog");
    catalog
        .with_transaction(|tx| -> Result<(), CatalogError> {
            let (version, identity): (String, String) = tx.query_row(
                "SELECT version.value, identity.value FROM catalog_meta version, catalog_meta identity
                 WHERE version.key = 'schema_version' AND identity.key = 'schema_identity'",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?;
            assert_eq!(version, SCHEMA_VERSION.to_string());
            assert_eq!(identity, SCHEMA_IDENTITY);
            let (revision, json, track_count, output): (i64, String, u32, String) = tx.query_row(
                "SELECT r.id, r.document_json, r.track_count, e.output_path
                 FROM sound_assembly_exports e JOIN sound_assembly_revisions r
                   ON r.id = e.assembly_revision_id WHERE e.id = 3",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            )?;
            assert_eq!((revision, track_count), (17, 8));
            assert_eq!(json, "{\"legacy\":true}");
            assert_eq!(output, "/legacy/mix.wav");

            let max_tracks = u32::try_from(echo_domain::MAX_ASSEMBLY_TRACKS).expect("track limit");
            tx.execute(
                "INSERT INTO sound_assembly_revisions VALUES
                 (NULL, 'mix', 2, 'Expanded mix', '{}', 900, ?1, ?1, 3)",
                [max_tracks],
            )?;
            assert_eq!(tx.last_insert_rowid(), 32);
            assert!(tx.execute(
                "UPDATE sound_assembly_revisions SET track_count = ?1 WHERE id = 32",
                [max_tracks + 1],
            ).is_err());
            let violations: i64 = tx.query_row(
                "SELECT count(*) FROM pragma_foreign_key_check",
                [],
                |row| row.get(0),
            )?;
            assert_eq!(violations, 0);
            Ok(())
        })
        .expect("read and extend migrated track history");
    drop(catalog);
    drop(open_catalog(&path).expect("migration is safe to reopen"));
    std::fs::remove_dir_all(root).expect("remove fixture");
}
