//! Catalog connection lifecycle and schema ownership.

use std::{
    io::Read,
    path::{Path, PathBuf},
    sync::Mutex,
};

use rusqlite::{Connection, OptionalExtension};

use crate::{
    error::{CatalogError, CatalogErrorKind},
    schema::{
        ADJUSTMENT_EFFECTS_MIGRATION_SQL, ANCIENT_COMPATIBLE_SCHEMA_VERSION,
        AUDIO_SEMANTIC_MIGRATION_SQL, AUDIO_SEMANTIC_PREDECESSOR_SCHEMA_VERSION,
        CHANNEL_REPAIR_MIGRATION_SQL, CHANNEL_REPAIR_SCHEMA_VERSION,
        CONVOLUTION_SPACE_MIGRATION_SQL, CONVOLUTION_SPACE_SCHEMA_VERSION,
        CREATIVE_VFX_MIGRATION_SQL, CREATIVE_VFX_SCHEMA_VERSION, CatalogSchemaRevision,
        DE_CLICK_MIGRATION_SQL, DE_HUM_MIGRATION_SQL, DE_PLOSIVE_SCHEMA_VERSION,
        DELIVERY_FORMATS_MIGRATION_SQL, DETERMINISTIC_VFX_SCHEMA_VERSION,
        DRIVE_ROTARY_SCHEMA_VERSION, EARLIEST_COMPATIBLE_SCHEMA_VERSION,
        EDITABLE_EFFECT_CHAIN_SCHEMA_VERSION, EFFECT_CHAIN_MIGRATION_SQL,
        FIXED_EFFECT_CHAIN_SCHEMA_VERSION, FREEZE_GRANULAR_SCHEMA_VERSION,
        INITIAL_COMPATIBLE_SCHEMA_VERSION, LEGACY_SCHEMA_VERSION, LISTENING_STATE_MIGRATION_SQL,
        LISTENING_STATE_SCHEMA_VERSION, LONG_AUDIO_MIGRATION_SQL,
        METADATA_CALIBRATION_MIGRATION_SQL, METADATA_CALIBRATION_SCHEMA_VERSION,
        OLDER_COMPATIBLE_SCHEMA_VERSION, OLDEST_COMPATIBLE_SCHEMA_VERSION,
        ORIGINAL_FIRST_SPECTRAL_MIGRATION_SQL, ORIGINAL_FIRST_SPECTRAL_SCHEMA_VERSION,
        PRE_CLIP_CAPACITY_SCHEMA_VERSION, PRE_MIXER_SCHEMA_IDENTITY, PRE_MIXER_SCHEMA_VERSION,
        PREVIOUS_SCHEMA_VERSION, PRIMITIVE_COMPATIBLE_SCHEMA_VERSION,
        PROCESSING_RECIPE_MANAGEMENT_MIGRATION_SQL, PROCESSING_RECIPE_MANAGEMENT_SCHEMA_VERSION,
        PROCESSING_RECIPES_MIGRATION_SQL, PROCESSING_RECIPES_SCHEMA_VERSION,
        RENDER_EXPORTS_MIGRATION_SQL, RENDERED_SPECTRAL_WORKING_COPY_EDIT_MIGRATION_SQL,
        RENDERED_SPECTRAL_WORKING_COPY_EDIT_SCHEMA_VERSION,
        RENDERED_SPECTRAL_WORKING_COPY_EXPORT_MIGRATION_SQL,
        RENDERED_SPECTRAL_WORKING_COPY_EXPORT_SCHEMA_VERSION,
        RENDERED_SPECTRAL_WORKING_COPY_MIGRATION_SQL,
        RENDERED_SPECTRAL_WORKING_COPY_SCHEMA_VERSION, RESTORATION_CHAIN_MIGRATION_SQL,
        RESTORATIVE_EFFECTS_SCHEMA_VERSION, SCHEMA_IDENTITY, SCHEMA_SQL, SCHEMA_VERSION,
        SEMANTIC_SEARCH_MIGRATION_SQL, SOUND_ASSEMBLY_MIGRATION_SQL,
        SOUND_ASSEMBLY_PREDECESSOR_SCHEMA_VERSION, SOUND_LIBRARY_PREDECESSOR_SCHEMA_VERSION,
        SOURCE_EDIT_MIGRATION_SQL, SOURCE_EDIT_SCHEMA_VERSION, SPACE_CHARACTERS_SCHEMA_VERSION,
        TRUE_STEREO_IR_MIGRATION_SQL, USER_ALBUMS_MIGRATION_SQL,
    },
};

/// Durable catalog handle. `SQLite` access is serialized through one mutex: the
/// catalog is a single writer and every reader takes the same lock.
#[derive(Debug)]
pub struct Catalog {
    connection: Mutex<Connection>,
    path: PathBuf,
}

/// Aggregate catalog status.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CatalogStats {
    /// Registered asset count.
    pub asset_count: u64,
    /// Append-only analysis record count.
    pub analysis_record_count: u64,
    /// On-disk schema version.
    pub schema_version: CatalogSchemaRevision,
}

/// Opens (creating if needed) a catalog at `path` and verifies the schema.
///
/// # Errors
///
/// Returns [`CatalogErrorKind::SchemaMismatch`] when an existing database does
/// not match the schema this binary supports; callers must not silently
/// downgrade or recreate a foreign catalog.
pub fn open_catalog(path: &Path) -> Result<Catalog, CatalogError> {
    if let Some(parent) = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
    {
        std::fs::create_dir_all(parent).map_err(CatalogError::from)?;
    }
    let connection = Connection::open(path)?;
    initialize_schema(&connection)?;
    Ok(Catalog {
        connection: Mutex::new(connection),
        path: path.to_owned(),
    })
}

/// The exact schema revision accepted by a read-only attachment.
#[must_use]
pub const fn supported_schema_revision() -> CatalogSchemaRevision {
    SCHEMA_VERSION
}

/// Failure specific to attaching an existing Catalog without filesystem writes.
#[derive(Debug, thiserror::Error)]
pub enum ReadOnlyCatalogError {
    #[error(transparent)]
    Catalog(#[from] CatalogError),
    #[error("{0}")]
    UnsupportedStorage(String),
}

/// Attaches an existing catalog without creating, initializing, or migrating it.
///
/// The connection uses `SQLITE_OPEN_READ_ONLY`; write attempts through the
/// usual transaction API fail. The canonical revision must already be current.
/// Callers that need migrations must explicitly use [`open_catalog`] instead.
/// Only a quiescent rollback-journal database is supported: WAL headers and
/// existing journal/WAL/SHM sidecars are refused before SQLite attachment.
/// This avoids read-only SQLite creating shared-memory sidecars. Callers must
/// not concurrently change the database's journal mode or replace its file.
///
/// # Errors
///
/// Returns [`CatalogErrorKind::SchemaMismatch`] for missing, malformed, older,
/// or unknown schema metadata, and a catalog error if the file cannot be read.
pub fn open_catalog_read_only(path: &Path) -> Result<Catalog, ReadOnlyCatalogError> {
    let path = path.canonicalize().map_err(CatalogError::from)?;
    verify_read_only_storage(&path)?;
    let connection = Connection::open_with_flags(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
        .map_err(CatalogError::from)?;
    let stored_version: Option<String> = connection
        .query_row(
            "SELECT value FROM catalog_meta WHERE key = 'schema_version'",
            [],
            |row| row.get(0),
        )
        .optional()
        .map_err(|error| {
            CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                format!("cannot read catalog schema revision: {error}"),
            )
        })?;
    if !stored_version.as_deref().is_some_and(|version| {
        version
            .parse::<CatalogSchemaRevision>()
            .is_ok_and(|revision| revision == SCHEMA_VERSION)
    }) {
        return Err(CatalogError::new(
            CatalogErrorKind::SchemaMismatch,
            format!(
                "read-only attachment requires schema {SCHEMA_VERSION}; found {}",
                stored_version.as_deref().unwrap_or("no schema revision"),
            ),
        )
        .into());
    }
    Ok(Catalog {
        connection: Mutex::new(connection),
        path,
    })
}

fn verify_read_only_storage(path: &Path) -> Result<(), ReadOnlyCatalogError> {
    let mut file = std::fs::File::open(path).map_err(CatalogError::from)?;
    let mut header = [0_u8; 20];
    file.read_exact(&mut header).map_err(|error| {
        CatalogError::new(
            CatalogErrorKind::SchemaMismatch,
            format!("invalid catalog header: {error}"),
        )
    })?;
    if &header[..16] != b"SQLite format 3\0" {
        return Err(CatalogError::new(
            CatalogErrorKind::SchemaMismatch,
            "file is not a SQLite catalog",
        )
        .into());
    }
    if header[18] != 1 || header[19] != 1 {
        return Err(ReadOnlyCatalogError::UnsupportedStorage(
            "read-only inspection requires a rollback-journal catalog; WAL storage is unsupported"
                .into(),
        ));
    }
    for suffix in ["-journal", "-wal", "-shm"] {
        let mut sidecar = path.as_os_str().to_os_string();
        sidecar.push(suffix);
        if Path::new(&sidecar)
            .try_exists()
            .map_err(CatalogError::from)?
        {
            return Err(ReadOnlyCatalogError::UnsupportedStorage(
                "read-only inspection requires a quiescent catalog without journal/WAL/SHM sidecars".into(),
            ));
        }
    }
    Ok(())
}

#[allow(clippy::too_many_lines)] // Explicit dispatch keeps every supported migration visible.
fn initialize_schema(connection: &Connection) -> Result<(), CatalogError> {
    connection.execute_batch(
        "CREATE TABLE IF NOT EXISTS catalog_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);",
    )?;
    let stored_version: Option<String> = connection
        .query_row(
            "SELECT value FROM catalog_meta WHERE key = 'schema_version'",
            [],
            |row| row.get(0),
        )
        .optional()?;
    match stored_version {
        Some(ref version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|v| v == crate::schema::MEMORY_INFO_PREDECESSOR) =>
        {
            let tx = connection.unchecked_transaction()?;
            tx.execute_batch(crate::memory_info::SCHEMA_SQL)?;
            tx.execute(
                "UPDATE catalog_meta SET value=?1 WHERE key='schema_version'",
                [PRE_MIXER_SCHEMA_VERSION.to_string()],
            )?;
            tx.execute(
                "UPDATE catalog_meta SET value=?1 WHERE key='schema_identity'",
                [PRE_MIXER_SCHEMA_IDENTITY],
            )?;
            tx.commit()?;
        }
        Some(ref version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == crate::schema::AUDIO_FORMATS_PREDECESSOR) =>
        {
            crate::delivery_formats::migrate(connection)?;
        }
        Some(ref version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| {
                    revision == crate::schema::GENERATED_AUDIO_PREDECESSOR
                        || revision == crate::schema::SELECTION_TRANSCRIPT_PREDECESSOR
                        || revision == crate::schema::SOURCE_DISCLOSURE_PREDECESSOR
                }) =>
        {
            // Add disclosure history and the current analysis vocabulary; old binaries must not
            // try to read a kind they cannot distinguish from whole-source ASR.
            let transaction = connection.unchecked_transaction()?;
            transaction.execute_batch(crate::source_disclosure::SCHEMA_SQL)?;
            transaction.execute_batch(crate::generated_audio::SCHEMA_SQL)?;
            transaction.execute_batch(crate::memory_info::SCHEMA_SQL)?;
            transaction.execute(
                "UPDATE catalog_meta SET value = ?1 WHERE key = 'schema_version'",
                [PRE_MIXER_SCHEMA_VERSION.to_string()],
            )?;
            transaction.execute(
                "UPDATE catalog_meta SET value = ?1 WHERE key = 'schema_identity'",
                [PRE_MIXER_SCHEMA_IDENTITY],
            )?;
            transaction.commit()?;
        }
        Some(ref version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == SOUND_LIBRARY_PREDECESSOR_SCHEMA_VERSION) =>
        {
            let transaction = connection.unchecked_transaction()?;
            crate::sound_library::migrate(&transaction)?;
            transaction.execute_batch(crate::source_disclosure::SCHEMA_SQL)?;
            transaction.execute_batch(crate::generated_audio::SCHEMA_SQL)?;
            transaction.execute_batch(crate::memory_info::SCHEMA_SQL)?;
            transaction.execute(
                "UPDATE catalog_meta SET value = ?1 WHERE key = 'schema_version'",
                [PRE_MIXER_SCHEMA_VERSION.to_string()],
            )?;
            transaction.execute(
                "UPDATE catalog_meta SET value = ?1 WHERE key = 'schema_identity'",
                [PRE_MIXER_SCHEMA_IDENTITY],
            )?;
            transaction.commit()?;
        }
        None => {
            connection.execute_batch(SCHEMA_SQL)?;
            connection.execute_batch(AUDIO_SEMANTIC_MIGRATION_SQL)?;
            connection.execute_batch(SOUND_ASSEMBLY_MIGRATION_SQL)?;
            let transaction = connection.unchecked_transaction()?;
            crate::sound_library::migrate(&transaction)?;
            transaction.execute_batch(crate::source_disclosure::SCHEMA_SQL)?;
            transaction.execute_batch(crate::generated_audio::SCHEMA_SQL)?;
            transaction.execute_batch(crate::memory_info::SCHEMA_SQL)?;
            transaction.commit()?;
            connection.execute(
                "INSERT INTO catalog_meta (key, value) VALUES ('schema_version', ?1)",
                [PRE_MIXER_SCHEMA_VERSION.to_string()],
            )?;
            connection.execute(
                "INSERT INTO catalog_meta (key, value) VALUES ('schema_identity', ?1)",
                [PRE_MIXER_SCHEMA_IDENTITY],
            )?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == SOUND_ASSEMBLY_PREDECESSOR_SCHEMA_VERSION) =>
        {
            migrate_sound_assembly_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| {
                    revision == RENDERED_SPECTRAL_WORKING_COPY_EXPORT_SCHEMA_VERSION
                }) =>
        {
            migrate_rendered_spectral_working_copy_export_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| {
                    revision == RENDERED_SPECTRAL_WORKING_COPY_EDIT_SCHEMA_VERSION
                }) =>
        {
            connection.execute_batch(SCHEMA_SQL)?;
            connection.execute_batch(AUDIO_SEMANTIC_MIGRATION_SQL)?;
            connection.execute_batch(SOUND_ASSEMBLY_MIGRATION_SQL)?;
            connection.execute_batch(crate::source_disclosure::SCHEMA_SQL)?;
            connection.execute_batch(crate::generated_audio::SCHEMA_SQL)?;
            connection.execute_batch(crate::memory_info::SCHEMA_SQL)?;
            // Identity is descriptive; the canonical revision is authoritative.
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| {
                    revision == RENDERED_SPECTRAL_WORKING_COPY_SCHEMA_VERSION
                }) =>
        {
            migrate_rendered_spectral_working_copy_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == ORIGINAL_FIRST_SPECTRAL_SCHEMA_VERSION) =>
        {
            migrate_original_first_spectral_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == FREEZE_GRANULAR_SCHEMA_VERSION) =>
        {
            migrate_true_stereo_ir_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == METADATA_CALIBRATION_SCHEMA_VERSION) =>
        {
            migrate_freeze_granular_vfx_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == CONVOLUTION_SPACE_SCHEMA_VERSION) =>
        {
            migrate_metadata_calibration_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == DRIVE_ROTARY_SCHEMA_VERSION) =>
        {
            migrate_convolution_space_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == DETERMINISTIC_VFX_SCHEMA_VERSION) =>
        {
            migrate_drive_rotary_vfx_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| {
                    matches!(
                        revision,
                        SCHEMA_VERSION
                            | PRE_CLIP_CAPACITY_SCHEMA_VERSION
                            | PRE_MIXER_SCHEMA_VERSION
                    )
                }) =>
        {
            connection.execute_batch(SCHEMA_SQL)?;
            connection.execute_batch(AUDIO_SEMANTIC_MIGRATION_SQL)?;
            connection.execute_batch(SOUND_ASSEMBLY_MIGRATION_SQL)?;
            connection.execute_batch(crate::source_disclosure::SCHEMA_SQL)?;
            connection.execute_batch(crate::generated_audio::SCHEMA_SQL)?;
            connection.execute_batch(crate::memory_info::SCHEMA_SQL)?;
            // Identity is descriptive; the canonical revision is authoritative.
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == AUDIO_SEMANTIC_PREDECESSOR_SCHEMA_VERSION) =>
        {
            migrate_audio_semantic_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == LISTENING_STATE_SCHEMA_VERSION) =>
        {
            migrate_deterministic_vfx_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == CREATIVE_VFX_SCHEMA_VERSION) =>
        {
            migrate_listening_state_and_deterministic_vfx_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == SPACE_CHARACTERS_SCHEMA_VERSION) =>
        {
            migrate_creative_vfx_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == PREVIOUS_SCHEMA_VERSION) =>
        {
            migrate_space_characters_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == CHANNEL_REPAIR_SCHEMA_VERSION) =>
        {
            migrate_channel_repair_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == DE_PLOSIVE_SCHEMA_VERSION) =>
        {
            migrate_de_plosive_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == SOURCE_EDIT_SCHEMA_VERSION) =>
        {
            migrate_source_edit_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == PROCESSING_RECIPE_MANAGEMENT_SCHEMA_VERSION) =>
        {
            migrate_processing_recipe_management_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == PROCESSING_RECIPES_SCHEMA_VERSION) =>
        {
            migrate_processing_recipes_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == RESTORATIVE_EFFECTS_SCHEMA_VERSION) =>
        {
            migrate_restorative_effects_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == EDITABLE_EFFECT_CHAIN_SCHEMA_VERSION) =>
        {
            migrate_editable_effect_chain_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == FIXED_EFFECT_CHAIN_SCHEMA_VERSION) =>
        {
            migrate_effect_chain_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == LEGACY_SCHEMA_VERSION) =>
        {
            migrate_delivery_formats_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == OLDER_COMPATIBLE_SCHEMA_VERSION) =>
        {
            migrate_restoration_chain_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == OLDEST_COMPATIBLE_SCHEMA_VERSION) =>
        {
            migrate_semantic_search_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == ANCIENT_COMPATIBLE_SCHEMA_VERSION) =>
        {
            migrate_long_audio_schema(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == PRIMITIVE_COMPATIBLE_SCHEMA_VERSION) =>
        {
            migrate_user_albums_and_long_audio(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == EARLIEST_COMPATIBLE_SCHEMA_VERSION) =>
        {
            migrate_render_exports_user_albums_and_long_audio(connection)?;
        }
        Some(version)
            if version
                .parse::<CatalogSchemaRevision>()
                .is_ok_and(|revision| revision == INITIAL_COMPATIBLE_SCHEMA_VERSION) =>
        {
            migrate_adjustment_effects_render_exports_user_albums_and_long_audio(connection)?;
        }
        Some(version) => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                format!(
                    "catalog at {} uses schema revision {version}, this binary supports \
                     {SCHEMA_VERSION} ({SCHEMA_IDENTITY})",
                    self_path_display(connection)?
                ),
            ));
        }
    }
    crate::delivery_formats::migrate(connection)?;
    let library_tables: i64 = connection.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN \
         ('sound_items', 'project_materials', 'assembly_memory_editions', 'project_adjustment_revisions', 'memory_waveform_artifacts', \
          'sound_user_state', 'memory_albums', 'memory_album_members')",
        [], |row| row.get(0),
    )?;
    match library_tables {
        8 => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has a partial sound-library schema",
            ));
        }
    }
    crate::schema::assembly_capacity::migrate(connection)?;
    Ok(())
}

fn migrate_audio_semantic_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    transaction.execute_batch(AUDIO_SEMANTIC_MIGRATION_SQL)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_sound_assembly_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_sound_assembly_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_original_first_spectral_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_original_first_spectral_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_rendered_spectral_working_copy_schema(
    connection: &Connection,
) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_rendered_spectral_working_copy_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_rendered_spectral_working_copy_export_schema(
    connection: &Connection,
) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_rendered_spectral_working_copy_export_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_metadata_calibration_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_true_stereo_ir_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_true_stereo_ir_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_freeze_granular_vfx_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    // Freeze, Granular, and their two stable chain-tail nodes are
    // backward-readable JSON additions. Keep authored revision bytes intact;
    // this dated boundary only prevents older binaries from dropping intent.
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_drive_rotary_vfx_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    // Drive, Rotary, and their stable chain tail are backward-readable JSON
    // additions. Historical authored bytes remain immutable; the dated
    // boundary ensures older binaries reject revisions they cannot preserve.
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_convolution_space_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    transaction.execute_batch(CONVOLUTION_SPACE_MIGRATION_SQL)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_listening_state_and_deterministic_vfx_schema(
    connection: &Connection,
) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_listening_state_migration(&transaction)?;
    // Spring, Digital Degrade, and the thirteenth effect node are backward-readable
    // JSON additions, so the physical Listening migration can advance directly to
    // the current dated boundary without rewriting authored adjustment bytes.
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_deterministic_vfx_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    // The new Spring enum, Digital Degrade settings, and thirteenth effect
    // node are backward-readable JSON changes. Keep historical bytes intact
    // while advancing the dated boundary so older binaries reject new intent.
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_creative_vfx_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_space_characters_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    // Character is a backward-readable field in reverb_json. Missing values
    // deterministically retain the existing Room algorithm.
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_channel_repair_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_channel_repair_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_de_plosive_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    // De-plosive is a backward-readable field in restoration_json. The dated
    // revision prevents older binaries from silently dropping authored intent.
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_source_edit_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_source_edit_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_processing_recipe_management_schema(
    connection: &Connection,
) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_processing_recipe_management_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_processing_recipes_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_processing_recipes_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_restorative_effects_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_editable_effect_chain_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_effect_chain_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_delivery_formats_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_delivery_formats_migration(&transaction)?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_restoration_chain_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    apply_restoration_chain_migration(&transaction)?;
    apply_delivery_formats_migration(&transaction)?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_semantic_search_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    transaction.execute_batch(SEMANTIC_SEARCH_MIGRATION_SQL)?;
    apply_restoration_chain_migration(&transaction)?;
    apply_delivery_formats_migration(&transaction)?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_long_audio_schema(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    transaction.execute_batch(LONG_AUDIO_MIGRATION_SQL)?;
    transaction.execute_batch(SEMANTIC_SEARCH_MIGRATION_SQL)?;
    apply_restoration_chain_migration(&transaction)?;
    apply_delivery_formats_migration(&transaction)?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_user_albums_and_long_audio(connection: &Connection) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    transaction.execute_batch(USER_ALBUMS_MIGRATION_SQL)?;
    transaction.execute_batch(LONG_AUDIO_MIGRATION_SQL)?;
    transaction.execute_batch(SEMANTIC_SEARCH_MIGRATION_SQL)?;
    apply_restoration_chain_migration(&transaction)?;
    apply_delivery_formats_migration(&transaction)?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_render_exports_user_albums_and_long_audio(
    connection: &Connection,
) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    transaction.execute_batch(RENDER_EXPORTS_MIGRATION_SQL)?;
    transaction.execute_batch(USER_ALBUMS_MIGRATION_SQL)?;
    transaction.execute_batch(LONG_AUDIO_MIGRATION_SQL)?;
    transaction.execute_batch(SEMANTIC_SEARCH_MIGRATION_SQL)?;
    apply_restoration_chain_migration(&transaction)?;
    apply_delivery_formats_migration(&transaction)?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn migrate_adjustment_effects_render_exports_user_albums_and_long_audio(
    connection: &Connection,
) -> Result<(), CatalogError> {
    let transaction = connection.unchecked_transaction()?;
    transaction.execute_batch(ADJUSTMENT_EFFECTS_MIGRATION_SQL)?;
    transaction.execute_batch(RENDER_EXPORTS_MIGRATION_SQL)?;
    transaction.execute_batch(USER_ALBUMS_MIGRATION_SQL)?;
    transaction.execute_batch(LONG_AUDIO_MIGRATION_SQL)?;
    transaction.execute_batch(SEMANTIC_SEARCH_MIGRATION_SQL)?;
    apply_restoration_chain_migration(&transaction)?;
    apply_delivery_formats_migration(&transaction)?;
    apply_effect_chain_migration(&transaction)?;
    apply_restorative_effects_migration(&transaction)?;
    finish_migration(&transaction)?;
    transaction.commit()?;
    Ok(())
}

fn finish_migration(transaction: &rusqlite::Transaction<'_>) -> Result<(), CatalogError> {
    transaction.execute_batch(METADATA_CALIBRATION_MIGRATION_SQL)?;
    apply_listening_state_migration(transaction)?;
    apply_creative_vfx_migration(transaction)?;
    apply_channel_repair_migration(transaction)?;
    apply_source_edit_migration(transaction)?;
    apply_processing_recipes_migration(transaction)?;
    apply_processing_recipe_management_migration(transaction)?;
    apply_convolution_space_migration(transaction)?;
    apply_true_stereo_ir_migration(transaction)?;
    apply_original_first_spectral_migration(transaction)?;
    apply_rendered_spectral_working_copy_migration(transaction)?;
    apply_rendered_spectral_working_copy_edit_migration(transaction)?;
    apply_rendered_spectral_working_copy_export_migration(transaction)?;
    apply_sound_assembly_migration(transaction)?;
    crate::sound_library::migrate(transaction)?;
    transaction.execute_batch(crate::source_disclosure::SCHEMA_SQL)?;
    transaction.execute_batch(crate::generated_audio::SCHEMA_SQL)?;
    transaction.execute_batch(crate::memory_info::SCHEMA_SQL)?;
    transaction.execute(
        "UPDATE catalog_meta SET value = ?1 WHERE key = 'schema_version'",
        [PRE_MIXER_SCHEMA_VERSION.to_string()],
    )?;
    transaction.execute(
        "INSERT INTO catalog_meta (key, value) VALUES ('schema_identity', ?1) \
         ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        [PRE_MIXER_SCHEMA_IDENTITY],
    )?;
    Ok(())
}

fn apply_sound_assembly_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let table_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN \
         ('sound_assemblies', 'sound_assembly_revisions', \
          'sound_assembly_clip_sources', 'sound_assembly_exports')",
        [],
        |row| row.get(0),
    )?;
    match table_count {
        0 => transaction.execute_batch(SOUND_ASSEMBLY_MIGRATION_SQL)?,
        4 => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has a partial sound-assembly schema",
            ));
        }
    }
    Ok(())
}

fn apply_rendered_spectral_working_copy_edit_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('rendered_spectral_working_copies') \
         WHERE name = 'working_render_content_hash'",
        [],
        |row| row.get(0),
    )?;
    match column_count {
        0 => transaction.execute_batch(RENDERED_SPECTRAL_WORKING_COPY_EDIT_MIGRATION_SQL)?,
        1 => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has an ambiguous rendered spectral working-copy edit schema",
            ));
        }
    }
    Ok(())
}

fn apply_rendered_spectral_working_copy_export_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let table_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' \
         AND name = 'render_export_working_copy_provenance'",
        [],
        |row| row.get(0),
    )?;
    match table_count {
        0 => transaction.execute_batch(RENDERED_SPECTRAL_WORKING_COPY_EXPORT_MIGRATION_SQL)?,
        1 => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has an ambiguous rendered spectral working-copy export schema",
            ));
        }
    }
    Ok(())
}

fn apply_rendered_spectral_working_copy_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let table_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' \
         AND name = 'rendered_spectral_working_copies'",
        [],
        |row| row.get(0),
    )?;
    match table_count {
        0 => transaction.execute_batch(RENDERED_SPECTRAL_WORKING_COPY_MIGRATION_SQL)?,
        1 => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has an ambiguous rendered spectral working-copy schema",
            ));
        }
    }
    Ok(())
}

fn apply_original_first_spectral_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'spectral_repair_json'",
        [],
        |row| row.get(0),
    )?;
    match column_count {
        0 => transaction.execute_batch(ORIGINAL_FIRST_SPECTRAL_MIGRATION_SQL)?,
        1 => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has an ambiguous Original-first spectral layer schema",
            ));
        }
    }
    Ok(())
}

fn apply_convolution_space_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let space_column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'space_json'",
        [],
        |row| row.get(0),
    )?;
    let table_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN \
         ('impulse_response_sources', 'impulse_response_preparations', \
          'impulse_response_imports')",
        [],
        |row| row.get(0),
    )?;
    match (space_column_count, table_count) {
        (0, 0) => transaction.execute_batch(CONVOLUTION_SPACE_MIGRATION_SQL)?,
        (1, 3) => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has a partial convolution-space schema".to_owned(),
            ));
        }
    }
    Ok(())
}

fn apply_true_stereo_ir_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let layout_column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('impulse_response_preparations') \
         WHERE name = 'layout_kind'",
        [],
        |row| row.get(0),
    )?;
    if layout_column_count == 1 {
        return Ok(());
    }
    if layout_column_count != 0 {
        return Err(CatalogError::new(
            CatalogErrorKind::SchemaMismatch,
            "catalog has an ambiguous impulse-response layout schema".to_owned(),
        ));
    }
    let invalid_preparations: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM impulse_response_preparations WHERE NOT \
         (preparation_version = 1 AND channel_count IN (1, 2))",
        [],
        |row| row.get(0),
    )?;
    if invalid_preparations != 0 {
        return Err(CatalogError::new(
            CatalogErrorKind::SchemaMismatch,
            "legacy impulse-response preparation cannot be assigned a layout".to_owned(),
        ));
    }
    transaction.execute_batch(TRUE_STEREO_IR_MIGRATION_SQL)?;
    Ok(())
}

fn apply_listening_state_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_user_state') \
         WHERE name = 'last_listened_at_millis'",
        [],
        |row| row.get(0),
    )?;
    if column_count == 0 {
        transaction.execute_batch(LISTENING_STATE_MIGRATION_SQL)?;
    }
    Ok(())
}

fn apply_creative_vfx_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'creative_vfx_json'",
        [],
        |row| row.get(0),
    )?;
    if column_count == 0 {
        transaction.execute_batch(CREATIVE_VFX_MIGRATION_SQL)?;
    }
    Ok(())
}

fn apply_channel_repair_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'channel_repair_json'",
        [],
        |row| row.get(0),
    )?;
    if column_count == 0 {
        transaction.execute_batch(CHANNEL_REPAIR_MIGRATION_SQL)?;
    }
    Ok(())
}

fn apply_source_edit_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let edit_timeline_column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'edit_timeline_json'",
        [],
        |row| row.get(0),
    )?;
    let effect_masks_column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'effect_masks_json'",
        [],
        |row| row.get(0),
    )?;
    match (edit_timeline_column_count, effect_masks_column_count) {
        (0, 0) => transaction.execute_batch(SOURCE_EDIT_MIGRATION_SQL)?,
        (1, 1) => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has an incomplete source edit schema",
            ));
        }
    }
    Ok(())
}

fn apply_processing_recipe_management_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let archived_column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('processing_recipes') \
         WHERE name = 'archived_at_millis'",
        [],
        |row| row.get(0),
    )?;
    let revert_table_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN (\
         'processing_recipe_application_reverts', \
         'processing_recipe_application_revert_targets')",
        [],
        |row| row.get(0),
    )?;
    match (archived_column_count, revert_table_count) {
        (0, 0) => transaction.execute_batch(PROCESSING_RECIPE_MANAGEMENT_MIGRATION_SQL)?,
        (1, 2) => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has an incomplete processing recipe management schema",
            ));
        }
    }
    Ok(())
}

fn apply_processing_recipes_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let table_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN (\
         'processing_recipes', 'processing_recipe_revisions', \
         'processing_recipe_application_batches', 'processing_recipe_application_targets')",
        [],
        |row| row.get(0),
    )?;
    match table_count {
        0 => transaction.execute_batch(PROCESSING_RECIPES_MIGRATION_SQL)?,
        4 => {}
        _ => {
            return Err(CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                "catalog has an incomplete processing recipe schema",
            ));
        }
    }
    Ok(())
}

fn apply_restoration_chain_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'restoration_json'",
        [],
        |row| row.get(0),
    )?;
    if column_count == 0 {
        transaction.execute_batch(RESTORATION_CHAIN_MIGRATION_SQL)?;
    }
    Ok(())
}

fn apply_restorative_effects_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let de_hum_column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'de_hum_json'",
        [],
        |row| row.get(0),
    )?;
    if de_hum_column_count == 0 {
        transaction.execute_batch(DE_HUM_MIGRATION_SQL)?;
    }

    let de_click_column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'de_click_json'",
        [],
        |row| row.get(0),
    )?;
    if de_click_column_count == 0 {
        transaction.execute_batch(DE_CLICK_MIGRATION_SQL)?;
    }
    Ok(())
}

fn apply_effect_chain_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let column_count: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM pragma_table_info('asset_adjustment_revisions') \
         WHERE name = 'effect_chain_json'",
        [],
        |row| row.get(0),
    )?;
    if column_count == 0 {
        transaction.execute_batch(EFFECT_CHAIN_MIGRATION_SQL)?;
    }
    Ok(())
}

fn apply_delivery_formats_migration(
    transaction: &rusqlite::Transaction<'_>,
) -> Result<(), CatalogError> {
    let supports_flac: i64 = transaction.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'render_exports' \
         AND sql LIKE '%flac24%'",
        [],
        |row| row.get(0),
    )?;
    if supports_flac == 0 {
        transaction.execute_batch(DELIVERY_FORMATS_MIGRATION_SQL)?;
    }
    Ok(())
}

fn catalog_error_into<E: From<CatalogError>>(error: rusqlite::Error) -> E {
    E::from(CatalogError::from(error))
}

fn self_path_display(connection: &Connection) -> Result<String, CatalogError> {
    let path: String = connection.query_row("PRAGMA database_list", [], |row| row.get(2))?;
    Ok(path)
}

impl Catalog {
    /// Returns the catalog file path.
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Runs `operation` inside one serialized catalog transaction.
    ///
    /// The caller chooses the error type; catalog failures convert into it.
    ///
    /// # Panics
    ///
    /// Panics when the catalog mutex is poisoned by a prior panic.
    ///
    /// # Errors
    ///
    /// Propagates any transaction or closure failure.
    pub fn with_transaction<T, E>(
        &self,
        operation: impl FnOnce(&rusqlite::Transaction<'_>) -> Result<T, E>,
    ) -> Result<T, E>
    where
        E: From<CatalogError>,
    {
        let connection = self.connection.lock().expect("catalog mutex poisoned");
        let transaction = connection
            .unchecked_transaction()
            .map_err(catalog_error_into)?;
        let result = operation(&transaction)?;
        transaction.commit().map_err(catalog_error_into)?;
        Ok(result)
    }

    /// Reads aggregate catalog status.
    ///
    /// # Panics
    ///
    /// Panics when the catalog mutex is poisoned by a prior panic.
    ///
    /// # Errors
    ///
    /// Propagates any catalog failure from the query.
    pub fn stats(&self) -> Result<CatalogStats, CatalogError> {
        let connection = self.connection.lock().expect("catalog mutex poisoned");
        let asset_count: i64 =
            connection.query_row("SELECT COUNT(*) FROM assets", [], |row| row.get(0))?;
        let analysis_record_count: i64 =
            connection.query_row("SELECT COUNT(*) FROM analysis_records", [], |row| {
                row.get(0)
            })?;
        let schema_version_text: String = connection.query_row(
            "SELECT value FROM catalog_meta WHERE key = 'schema_version'",
            [],
            |row| row.get(0),
        )?;
        let schema_version = schema_version_text.parse().map_err(|_| {
            CatalogError::new(
                CatalogErrorKind::SchemaMismatch,
                format!("catalog stores malformed schema revision {schema_version_text}"),
            )
        })?;
        Ok(CatalogStats {
            asset_count: u64::try_from(asset_count).expect("count is non-negative"),
            analysis_record_count: u64::try_from(analysis_record_count)
                .expect("count is non-negative"),
            schema_version,
        })
    }
}

#[cfg(test)]
mod tests;
