//! Optional local timing guide bound to the exact existing Vox v1 request.
use super::*;

const AUDIO: &str = "reference.wav";
const MANIFEST: &str = "reference.json";

pub(crate) fn path(
    session: &LibrarySession,
    home: &Path,
    id: &str,
    publish: bool,
) -> Result<String> {
    let request_file = PathBuf::from(request_path(session, home, id)?);
    let directory = request_file
        .parent()
        .ok_or_else(|| error("missing Vox task folder"))?;
    let id = Uuid::parse_str(id).map_err(error)?;
    let _guard = checked(store::lock(directory))?;
    session.catalog.with_transaction(|tx| {
        let (task, request) = read_task(tx, id)?;
        pending(&task)?;
        check_target(tx, &request)?;
        checked(store::ensure_unconsumed(directory))?;
        checked(store::check_request_file(
            home,
            id,
            task.request_json.as_bytes(),
        ))?;
        let target = &request.target;
        if target.end_ms <= target.start_ms {
            return Err(error("a Vox timing guide requires a nonempty range"));
        }
        let audio = directory.join(AUDIO);
        if checked(store::exists(&directory.join(MANIFEST)))? {
            return Err(error("this Vox request already has a timing guide"));
        }
        if publish {
            let frames = (target.end_ms - target.start_ms) * 48;
            let meta = std::fs::symlink_metadata(&audio).map_err(error)?;
            if !meta.file_type().is_file() || meta.len() > frames * 4 + 65_536 {
                return Err(error("invalid Vox timing guide file"));
            }
            let reader = hound::WavReader::open(&audio).map_err(error)?;
            let spec = reader.spec();
            if spec.channels != 2
                || spec.sample_rate != 48_000
                || spec.bits_per_sample != 16
                || spec.sample_format != hound::SampleFormat::Int
                || u64::from(reader.duration()) != frames
                || meta.len() < frames * 4 + 44
            {
                return Err(error("Vox timing guide does not match the requested range"));
            }
            let hash = echo_core::hash_file(&audio).map_err(error)?;
            checked(store::publish_json(
                &directory.join(MANIFEST),
                &json!({
                    "schema": "wave.reference-audio/1",
                    "request_id": id,
                    "request_blake3": task.request_hash,
                    "audio_file": AUDIO,
                    "audio_blake3": hash.to_string(),
                    "sample_rate_hz": 48_000,
                    "channels": 2,
                    "frames": frames,
                    "start_ms": target.start_ms,
                    "end_ms": target.end_ms
                }),
            ))?;
        }
        Ok(audio.to_string_lossy().into_owned())
    })
}
