//! Admission of a locally auditioned clip take and its arrangement revision.
use super::{
    LibrarySession, SessionError, check_assembly_revision, now_millis, parse_assembly_id,
    session_error,
};
use crate::ffi::SoundAssemblyRevisionWire;
use echo_catalog::{
    AssetLookup, AssetRegistrationInput, RegisterAsset, SourceMetadata, SourceMetadataEntry,
    asset_source_disclosure, latest_sound_assembly, record_sound_assembly,
};
use echo_domain::{AssemblyClipId, AssetId, ContentHash};
use rusqlite::{Transaction, params};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Read,
    path::{Path, PathBuf},
};

type Result<T> = std::result::Result<T, SessionError>;

fn io_error(error: impl std::fmt::Display) -> SessionError {
    session_error(error.to_string())
}

fn digests(path: &Path) -> Result<(String, ContentHash)> {
    let mut input = fs::File::open(path).map_err(io_error)?;
    let mut hasher = Sha256::new();
    let mut content = blake3::Hasher::new();
    let mut buffer = vec![0; 256 * 1024];
    loop {
        let count = input.read(&mut buffer).map_err(io_error)?;
        if count == 0 {
            return Ok((
                format!("{:x}", hasher.finalize()),
                content.finalize().into(),
            ));
        }
        hasher.update(&buffer[..count]);
        content.update(&buffer[..count]);
    }
}

struct Candidate<'a> {
    path: &'a Path,
    hash: ContentHash,
    duration: u64,
    title: &'a str,
    disclosure: String,
}

fn admit_source(
    tx: &Transaction<'_>,
    root: &Path,
    candidate: &Candidate<'_>,
    installed: &mut Option<PathBuf>,
) -> Result<AssetId> {
    if let AssetLookup::Found(asset) = echo_catalog::find_by_content_hash(tx, candidate.hash)? {
        let path = root
            .join(&asset.original.path)
            .canonicalize()
            .map_err(io_error)?;
        if !path.starts_with(root)
            || asset.original.duration_millis != Some(candidate.duration)
            || echo_core::hash_file(&path).map_err(io_error)? != candidate.hash
            || (!candidate.disclosure.is_empty()
                && asset_source_disclosure(tx, asset.id)?.portable_comment()
                    != candidate.disclosure)
        {
            return Err(session_error(
                "matching clip audio has conflicting source metadata",
            ));
        }
        return Ok(asset.id);
    }

    let relative = Path::new("media")
        .join(candidate.hash.to_string())
        .join("clip-speed.wav");
    let destination = root.join(&relative);
    let folder = destination
        .parent()
        .ok_or_else(|| session_error("invalid project media path"))?;
    fs::create_dir_all(folder).map_err(io_error)?;
    if !folder.canonicalize().map_err(io_error)?.starts_with(root) {
        return Err(session_error("project media path left the project"));
    }
    let staging = tempfile::NamedTempFile::new_in(folder).map_err(io_error)?;
    let size = fs::copy(candidate.path, staging.path()).map_err(io_error)?;
    if echo_core::hash_file(staging.path()).map_err(io_error)? != candidate.hash {
        return Err(session_error("clip preview changed during adoption"));
    }
    staging.as_file().sync_all().map_err(io_error)?;
    match fs::hard_link(staging.path(), &destination) {
        Ok(()) => *installed = Some(destination),
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {
            if destination.is_symlink()
                || echo_core::hash_file(&destination).map_err(io_error)? != candidate.hash
            {
                return Err(session_error("project media contains conflicting bytes"));
            }
        }
        Err(error) => return Err(io_error(error)),
    }

    let RegisterAsset::Created(asset) = echo_catalog::register_asset(
        tx,
        &AssetRegistrationInput {
            content_hash: candidate.hash,
            path: &relative,
            size_bytes: size,
            codec: Some("pcm_f32le"),
            duration_millis: Some(candidate.duration),
            recorded_at_millis: None,
            imported_at_millis: now_millis(),
        },
    )?
    else {
        return Err(session_error("clip speed source changed during adoption"));
    };
    echo_catalog::set_sound_membership(tx, &asset.id.to_string(), false, false, "")?;
    let mut entries = vec![SourceMetadataEntry {
        key: "title".into(),
        value: candidate.title.into(),
    }];
    if !candidate.disclosure.is_empty() {
        entries.push(SourceMetadataEntry {
            key: "comment".into(),
            value: candidate.disclosure.clone(),
        });
    }
    echo_catalog::record_source_metadata(
        tx,
        asset.id,
        &SourceMetadata {
            container_format: "wav".into(),
            sample_rate: 48000,
            channel_count: 2,
            entries,
        },
        None,
    )?;
    Ok(asset.id)
}

impl LibrarySession {
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn adopt_clip_speed(
        &self,
        assembly_id: &str,
        revision_id: i64,
        clip_id: &str,
        speed: u16,
        path: &str,
        sha256: &str,
        title: &str,
    ) -> Result<SoundAssemblyRevisionWire> {
        if !self.independent || revision_id <= 0 {
            return Err(session_error(
                "clip speed requires a saved Wave project revision",
            ));
        }
        let root = self
            .catalog
            .path()
            .parent()
            .ok_or_else(|| session_error("missing private project root"))?
            .canonicalize()
            .map_err(io_error)?;
        let assembly_id = parse_assembly_id(assembly_id)?;
        let clip_id: AssemblyClipId = clip_id.parse().map_err(io_error)?;
        let path = Path::new(path).canonicalize().map_err(io_error)?;
        let (actual_digest, hash) = digests(&path)?;
        if actual_digest != sha256 {
            return Err(session_error("clip preview changed; prepare it again"));
        }
        let probe = echo_bridge::probe(&path).map_err(|error| session_error(error.message))?;
        let mut installed = None;
        let saved = self.catalog.with_transaction(|tx| -> Result<_> {
            let latest = latest_sound_assembly(tx, assembly_id)?;
            check_assembly_revision(Some(revision_id), latest.as_ref())?;
            let latest = latest.ok_or_else(|| session_error("clip speed project is unavailable"))?;
            let source = latest.assembly.tracks().iter().flat_map(|track| track.clips())
                .find(|clip| clip.id() == clip_id).ok_or_else(|| session_error("clip no longer exists"))?;
            let duration = source.speed_duration_millis(speed)
                .ok_or_else(|| session_error("clip speed is outside the supported range"))?;
            if !probe.has_audio || probe.codec_name != "pcm_f32le" || probe.sample_rate != 48000
                || probe.channel_count != 2 || probe.duration_millis != duration || duration > 3_600_000 {
                return Err(session_error("clip speed preview has unexpected audio geometry"));
            }
            let disclosure = asset_source_disclosure(tx, source.asset_id())?.portable_comment();
            let candidate = Candidate { path: &path, hash, duration, title, disclosure };
            let asset_id = admit_source(tx, &root, &candidate, &mut installed)?;
            let edited = latest.assembly.replace_clip_speed(clip_id, asset_id, speed).map_err(session_error)?;
            echo_catalog::attach_project_material(tx, &assembly_id.to_string(), &asset_id.to_string())?;
            let saved = record_sound_assembly(tx, &edited, now_millis())?;
            let receipt = json!({"clip_id": clip_id, "percent": speed, "base_revision": revision_id,
                "source_asset_id": source.asset_id(), "source_adjustment_revision": source.adjustment_revision_id(),
                "source_start_millis": source.source_start_millis(), "source_end_millis": source.source_end_millis(),
                "asset_id": asset_id, "sha256": sha256});
            tx.execute("INSERT INTO catalog_meta(key,value) VALUES(?1,?2)", params![
                format!("wave.clip_speed.v1/{assembly_id}/{}", saved.revision_id), receipt.to_string(),
            ]).map_err(io_error)?;
            Ok(saved)
        });
        if saved.is_err()
            && let Some(path) = installed
        {
            let _ = fs::remove_file(path);
        }
        self.resolve_sound_assembly_revision(&saved?)
    }
}

#[cfg(test)]
mod tests;
