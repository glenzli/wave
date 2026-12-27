//! Upgrades the mixer revision table while preserving revision IDs and references.

use rusqlite::{Connection, Transaction, TransactionBehavior};

use super::{
    PRE_CLIP_CAPACITY_SCHEMA_VERSION, PRE_MIXER_SCHEMA_VERSION, SCHEMA_IDENTITY, SCHEMA_VERSION,
};
use crate::{CatalogError, CatalogErrorKind};

const LEGACY_TRACK_CONSTRAINT: &str = "CHECK (track_count BETWEEN 1 AND 8)";
const LEGACY_CLIP_CONSTRAINT: &str = "CHECK (clip_count BETWEEN 1 AND 256)";
const EXPAND_CAPACITY: &str = concat!(
    assembly_revision_table!("sound_assembly_revisions_expanded"),
    r"
INSERT INTO sound_assembly_revisions_expanded
    (id, assembly_id, revision_number, name, document_json, duration_millis,
     track_count, clip_count, created_at_millis)
    SELECT id, assembly_id, revision_number, name, document_json, duration_millis,
           track_count, clip_count, created_at_millis
    FROM sound_assembly_revisions;
UPDATE sqlite_sequence
    SET seq = max(seq, coalesce((
        SELECT seq FROM sqlite_sequence WHERE name = 'sound_assembly_revisions'
    ), 0))
    WHERE name = 'sound_assembly_revisions_expanded';
DROP TABLE sound_assembly_revisions;
ALTER TABLE sound_assembly_revisions_expanded RENAME TO sound_assembly_revisions;
CREATE INDEX sound_assembly_revisions_latest
    ON sound_assembly_revisions (assembly_id, revision_number DESC);
"
);

fn migration_state(connection: &Connection) -> Result<(bool, bool), CatalogError> {
    let (sql, version): (String, String) = connection.query_row(
        "SELECT sql, (SELECT value FROM catalog_meta WHERE key = 'schema_version')
         FROM sqlite_master WHERE type = 'table' AND name = 'sound_assembly_revisions'",
        [],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    let legacy_tracks = sql.contains(LEGACY_TRACK_CONSTRAINT);
    let legacy_clips = sql.contains(LEGACY_CLIP_CONSTRAINT);
    if (!legacy_tracks && !sql.contains("CHECK (track_count BETWEEN 1 AND 32)"))
        || (!legacy_clips && !sql.contains("CHECK (clip_count BETWEEN 1 AND 1024)"))
    {
        return Err(CatalogError::new(
            CatalogErrorKind::SchemaMismatch,
            "unknown assembly capacity constraint",
        ));
    }
    Ok((
        legacy_tracks || legacy_clips,
        version == PRE_MIXER_SCHEMA_VERSION.to_string()
            || version == PRE_CLIP_CAPACITY_SCHEMA_VERSION.to_string(),
    ))
}

pub(crate) fn migrate(connection: &Connection) -> Result<(), CatalogError> {
    if migration_state(connection)? == (false, false) {
        return Ok(());
    }

    // SQLite needs foreign keys disabled on this connection while replacing the parent table.
    let foreign_keys: bool =
        connection.pragma_query_value(None, "foreign_keys", |row| row.get(0))?;
    connection.pragma_update(None, "foreign_keys", false)?;
    let result = (|| {
        let tx = Transaction::new_unchecked(connection, TransactionBehavior::Immediate)?;
        let (needs_capacity, needs_version) = migration_state(&tx)?;
        if needs_capacity {
            tx.execute_batch(EXPAND_CAPACITY)?;
            let violations: i64 =
                tx.query_row("SELECT count(*) FROM pragma_foreign_key_check", [], |row| {
                    row.get(0)
                })?;
            if violations != 0 {
                return Err(CatalogError::new(
                    CatalogErrorKind::Constraint,
                    "assembly mixer migration contains broken references",
                ));
            }
        }
        if needs_version {
            tx.execute(
                "UPDATE catalog_meta SET value = ?1 WHERE key = 'schema_version'",
                [SCHEMA_VERSION.to_string()],
            )?;
            tx.execute(
                "INSERT INTO catalog_meta (key, value) VALUES ('schema_identity', ?1)
                 ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                [SCHEMA_IDENTITY],
            )?;
        }
        tx.commit()?;
        Ok(())
    })();
    connection.pragma_update(None, "foreign_keys", foreign_keys)?;
    result
}

#[cfg(test)]
mod tests;
