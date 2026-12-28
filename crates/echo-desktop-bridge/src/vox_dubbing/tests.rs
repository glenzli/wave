use super::*;
use std::fs;

#[test]
fn publishes_optional_guide_bound_to_unchanged_v1_request() {
    let fixture = Fixture::new();
    let request = fixture.task(DubbingMode::Replace, 500, 1500);
    let id = request.request_id.to_string();
    let directory = fixture.path(&request);
    let original = fs::read(directory.join("request.json")).unwrap();
    let output = reference::path(&fixture.session, &fixture.home, &id, false).unwrap();
    fs::write(&output, wav(48000, 2, 47999, false)).unwrap();
    assert!(reference::path(&fixture.session, &fixture.home, &id, true).is_err());
    assert!(!directory.join("reference.json").exists());
    fs::write(&output, wav(48000, 2, 48000, false)).unwrap();
    reference::path(&fixture.session, &fixture.home, &id, true).unwrap();
    let guide: Value =
        serde_json::from_slice(&fs::read(directory.join("reference.json")).unwrap()).unwrap();
    assert_eq!(guide["frames"], 48000);
    assert_eq!(guide["start_ms"], 500);
    assert_eq!(guide["end_ms"], 1500);
    assert_eq!(guide["request_blake3"], protocol::digest(&original));
    assert_eq!(original, fs::read(directory.join("request.json")).unwrap());
    assert!(reference::path(&fixture.session, &fixture.home, &id, false).is_err());
}

struct Fixture {
    base: PathBuf,
    root: PathBuf,
    home: PathBuf,
    session: LibrarySession,
    assembly: SoundAssemblyRevision,
    asset: AssetId,
    original: Vec<u8>,
}
impl Fixture {
    fn new() -> Self {
        let base = std::env::temp_dir().join(format!("wave-vox-{}", Uuid::new_v4()));
        let root = base.join("editor");
        let home = base.join("tasks");
        fs::create_dir_all(&base).unwrap();
        let source = base.join("original.wav");
        let original = wav(24000, 1, 5 * 24000, false);
        fs::write(&source, &original).unwrap();
        let id = crate::editor_session::import(&root, &source).unwrap();
        let session = crate::editor_session::open(&root).unwrap();
        let asset: AssetId = id.parse().unwrap();
        let tracks = vec![
            AssemblyTrack::new(
                AssemblyTrackId::new(),
                "dialogue".into(),
                0,
                0,
                false,
                false,
                vec![clip(asset, 0, 4000), clip(asset, 4500, 500)],
            )
            .unwrap(),
            AssemblyTrack::new(
                AssemblyTrackId::new(),
                "background".into(),
                0,
                0,
                false,
                false,
                vec![clip(asset, 500, 4000)],
            )
            .unwrap(),
        ];
        let doc = SoundAssembly::new(
            SoundAssemblyId::new(),
            "fixture".into(),
            AssemblyMaster::standard(),
            tracks,
        )
        .unwrap();
        let assembly = session
            .catalog
            .with_transaction(|tx| echo_catalog::record_sound_assembly(tx, &doc, now_millis()))
            .unwrap();
        Self {
            base,
            root,
            home,
            session,
            assembly,
            asset,
            original,
        }
    }
    fn spec(&self, mode: DubbingMode, start: u64, end: u64) -> Value {
        json!({"placement":{"project_id":self.assembly.assembly.id(),"revision_id":self.assembly.revision_id,
            "mode":mode,"track_id":self.assembly.assembly.tracks()[0].id(),"clip_id":null,
            "start_ms":start,"end_ms":end},"text":"voice","context":""})
    }
    fn task(&self, mode: DubbingMode, start: u64, end: u64) -> Request {
        let made: Value = serde_json::from_str(
            &create(
                &self.session,
                &self.home,
                &self.spec(mode, start, end).to_string(),
            )
            .unwrap(),
        )
        .unwrap();
        serde_json::from_value(made["request"].clone()).unwrap()
    }
    fn path(&self, req: &Request) -> PathBuf {
        store::task_dir(&self.home, req.request_id)
    }
    fn publish(&self, request: &Request, frames: u64) -> Value {
        let folder = self.path(request);
        let audio = wav(24000, 1, frames, true);
        let manifest = manifest(
            request.request_id,
            Some(protocol::digest(
                &fs::read(folder.join("request.json")).unwrap(),
            )),
            &audio,
            frames,
        );
        fs::write(folder.join("voice.wav"), audio).unwrap();
        fs::write(folder.join("result.json"), manifest.to_string()).unwrap();
        manifest
    }
    fn selection(req: &Request) -> Value {
        json!({"request_id":req.request_id,"standalone_path":null})
    }
    fn review(&self, req: &Request) -> Value {
        serde_json::from_str(
            &review(
                &self.session,
                &self.home,
                &self.base.join("previews"),
                &Self::selection(req).to_string(),
            )
            .unwrap(),
        )
        .unwrap()
    }
    fn apply_spec(&self, req: &Request, review: &Value) -> Value {
        json!({"selection":Self::selection(req),"manifest_hash":review["manifest_hash"],
            "project_id":self.assembly.assembly.id(),"revision_id":self.assembly.revision_id,"placement":null,"overlay_name":"Vox"})
    }
    fn counts(&self) -> (i64, i64, i64) {
        self.session
            .catalog
            .with_transaction(|tx| {
                Ok::<_, echo_catalog::CatalogError>((
                    tx.query_row("SELECT count(*) FROM assets", [], |r| r.get(0))?,
                    tx.query_row("SELECT count(*) FROM sound_assembly_revisions", [], |r| {
                        r.get(0)
                    })?,
                    tx.query_row("SELECT count(*) FROM jobs", [], |r| r.get(0))?,
                ))
            })
            .unwrap()
    }
    fn assert_original(&self) {
        let path = self
            .session
            .catalog
            .with_transaction(|tx| match echo_catalog::find_by_id(tx, self.asset)? {
                AssetLookup::Found(a) => Ok::<_, echo_catalog::CatalogError>(a.original.path),
                _ => panic!("missing source"),
            })
            .unwrap();
        assert_eq!(fs::read(self.root.join(path)).unwrap(), self.original);
        assert_eq!(
            fs::read(self.base.join("original.wav")).unwrap(),
            self.original
        );
    }
    fn close(self) {
        let base = self.base.clone();
        drop(self);
        fs::remove_dir_all(base).unwrap();
    }
}
fn clip(asset: AssetId, start: u64, duration: u64) -> AssemblyClip {
    AssemblyClip::new(
        AssemblyClipId::new(),
        asset,
        0,
        0,
        duration,
        start,
        0,
        0,
        0,
        0,
        FadeCurve::Linear,
        FadeCurve::Linear,
        false,
    )
    .unwrap()
}
fn chunk(w: &mut Vec<u8>, tag: &[u8; 4], payload: &[u8]) {
    w.extend(tag);
    w.extend((payload.len() as u32).to_le_bytes());
    w.extend(payload);
    if payload.len() % 2 != 0 {
        w.push(0);
    }
}
fn wav(rate: u32, channels: u16, frames: u64, generated: bool) -> Vec<u8> {
    let mut w = b"RIFF\0\0\0\0WAVE".to_vec();
    let mut fmt = Vec::new();
    fmt.extend(1_u16.to_le_bytes());
    fmt.extend(channels.to_le_bytes());
    fmt.extend(rate.to_le_bytes());
    fmt.extend((rate * u32::from(channels) * 2).to_le_bytes());
    fmt.extend((channels * 2).to_le_bytes());
    fmt.extend(16_u16.to_le_bytes());
    chunk(&mut w, b"fmt ", &fmt);
    chunk(
        &mut w,
        b"data",
        &vec![0; (frames * u64::from(channels) * 2) as usize],
    );
    if generated {
        let mut comment = echo_domain::encode_portable_disclosure([
            echo_domain::SourceDisclosureKind::AiGenerated,
        ])
        .into_bytes();
        comment.push(0);
        let mut info = b"INFO".to_vec();
        chunk(&mut info, b"ICMT", &comment);
        chunk(&mut w, b"LIST", &info);
    }
    let size = (w.len() - 8) as u32;
    w[4..8].copy_from_slice(&size.to_le_bytes());
    w
}
fn manifest(id: Uuid, request_hash: Option<String>, audio: &[u8], frames: u64) -> Value {
    json!({"schema":RESULT_SCHEMA,"request_id":id,"request_blake3":request_hash,
        "audio_file":"voice.wav","audio_blake3":protocol::digest(audio),"audio_bytes":audio.len(),
        "sample_rate_hz":24000,"channels":1,"frames":frames,"duration_ms":((frames*1000+12000)/24000).max(1),
        "vox_project_id":"vox-project","source_revision":"revision","take_id":"take","take_kind":"segment",
        "text":"voice","origin":"ai_generated"})
}

#[test]
fn task_survives_project_save_and_returns_one_durable_revision_with_replay_protection() {
    let f = Fixture::new();
    let req = f.task(DubbingMode::Insert, 1000, 1000);
    f.publish(&req, 24000);
    let project = f.base.join("first.wave");
    crate::editor_project::save(&f.root, &project).unwrap();
    let reopened = f.base.join("reopened");
    crate::editor_project::open(&project, &reopened).unwrap();
    let s = crate::editor_session::open(&reopened).unwrap();
    let checked: Value = serde_json::from_str(
        &review(
            &s,
            &f.home,
            &f.base.join("preview"),
            &Fixture::selection(&req).to_string(),
        )
        .unwrap(),
    )
    .unwrap();
    let receipt: Receipt = serde_json::from_str(
        &apply(&s, &f.home, &f.apply_spec(&req, &checked).to_string()).unwrap(),
    )
    .unwrap();
    assert!(receipt.revision_id > f.assembly.revision_id);
    let applied = s
        .catalog
        .with_transaction(|tx| echo_catalog::latest_sound_assembly(tx, receipt.project_id))
        .unwrap()
        .unwrap();
    assert_eq!(applied.assembly.duration_millis(), 6000);
    s.catalog
        .with_transaction(|tx| {
            assert_eq!(
                echo_catalog::project_material_ids(tx, &receipt.project_id.to_string())?,
                vec![receipt.asset_id.to_string()]
            );
            let source = echo_catalog::asset_source_disclosure(tx, receipt.asset_id)?;
            assert!(source.has_generated_source());
            assert_eq!(
                source.sources[0].origin,
                echo_catalog::SourceDisclosureOrigin::VoxHandoff
            );
            assert_eq!(
                source.sources[0].vox_handoff.as_ref().unwrap()["manifest"]["request_id"],
                receipt.request_id.to_string()
            );
            assert!(
                echo_catalog::record_source_disclosure(tx, receipt.asset_id, 0, &[], now_millis())
                    .is_err()
            );
            echo_catalog::record_sound_assembly(tx, &f.assembly.assembly, now_millis())?;
            Ok::<_, echo_catalog::CatalogError>(())
        })
        .unwrap();
    assert!(apply(&s, &f.home, &f.apply_spec(&req, &checked).to_string()).is_err());
    // An older saved copy also cannot replay the same request.
    assert!(
        apply(
            &f.session,
            &f.home,
            &f.apply_spec(&req, &checked).to_string()
        )
        .is_err()
    );
    let final_project = f.base.join("after.wave");
    crate::editor_project::save(&reopened, &final_project).unwrap();
    let final_root = f.base.join("final");
    crate::editor_project::open(&final_project, &final_root).unwrap();
    let saved = crate::editor_session::open(&final_root).unwrap();
    assert!(
        list(&saved, &f.home, &receipt.project_id.to_string())
            .unwrap()
            .contains("applied")
    );
    f.assert_original();
    drop(saved);
    drop(s);
    f.close();
}

#[test]
fn stale_cancelled_mismatched_and_over_budget_returns_never_admit_media() {
    let f = Fixture::new();
    let before = f.counts();
    let too_long = f.task(DubbingMode::Replace, 1000, 2000);
    f.publish(&too_long, 24001); // rounds to 1000ms but exceeds exact-frame budget
    assert!(
        review(
            &f.session,
            &f.home,
            &f.base.join("preview"),
            &Fixture::selection(&too_long).to_string()
        )
        .unwrap_err()
        .message
        .contains("longer")
    );
    let cancelled = f.task(DubbingMode::Overlay, 1000, 2000);
    cancel(&f.session, &f.home, &cancelled.request_id.to_string()).unwrap();
    f.publish(&cancelled, 24000);
    assert!(
        review(
            &f.session,
            &f.home,
            &f.base.join("preview"),
            &Fixture::selection(&cancelled).to_string()
        )
        .is_err()
    );
    let changed = f.task(DubbingMode::Overlay, 1000, 2000);
    f.publish(&changed, 24000);
    let mut raw = fs::read(f.path(&changed).join("request.json")).unwrap();
    raw.push(b' ');
    fs::write(f.path(&changed).join("request.json"), raw).unwrap();
    assert!(
        review(
            &f.session,
            &f.home,
            &f.base.join("preview"),
            &Fixture::selection(&changed).to_string()
        )
        .is_err()
    );
    let stale = f.task(DubbingMode::Overlay, 1000, 2000);
    f.publish(&stale, 24000);
    let checked = f.review(&stale);
    let renamed = SoundAssembly::new(
        f.assembly.assembly.id(),
        "changed".into(),
        f.assembly.assembly.master(),
        f.assembly.assembly.tracks().to_vec(),
    )
    .unwrap();
    f.session
        .catalog
        .with_transaction(|tx| echo_catalog::record_sound_assembly(tx, &renamed, now_millis()))
        .unwrap();
    assert!(
        apply(
            &f.session,
            &f.home,
            &f.apply_spec(&stale, &checked).to_string()
        )
        .unwrap_err()
        .message
        .contains("changed")
    );
    let after = f.counts();
    assert_eq!(after, (before.0, before.1 + 1, before.2));
    f.assert_original();
    f.close();
}

#[test]
fn changed_result_and_bad_audio_fail_before_media_publication() {
    let f = Fixture::new();
    let before = f.counts();
    let req = f.task(DubbingMode::Overlay, 1000, 2000);
    let mut m = f.publish(&req, 24000);
    let checked = f.review(&req);
    m["text"] = json!("different");
    fs::write(f.path(&req).join("result.json"), m.to_string()).unwrap();
    assert!(
        apply(
            &f.session,
            &f.home,
            &f.apply_spec(&req, &checked).to_string()
        )
        .is_err()
    );
    let audio = f.path(&req).join("voice.wav");
    let mut content = fs::read(&audio).unwrap();
    content[44] = 1;
    fs::write(audio, content).unwrap();
    assert!(
        review(
            &f.session,
            &f.home,
            &f.base.join("preview"),
            &Fixture::selection(&req).to_string()
        )
        .is_err()
    );
    assert_eq!(f.counts(), before);
    f.assert_original();
    f.close();
}

#[test]
fn standalone_clips_require_explicit_target_and_preserve_existing_original() {
    let f = Fixture::new();
    let directory = f.base.join("standalone");
    fs::create_dir(&directory).unwrap();
    let file = directory.join("result.json");
    let audio = wav(24000, 1, 24000, true);
    fs::write(directory.join("voice.wav"), &audio).unwrap();
    fs::write(
        &file,
        manifest(Uuid::new_v4(), None, &audio, 24000).to_string(),
    )
    .unwrap();
    let selection = json!({"request_id":null,"standalone_path":file});
    let preview: Value = serde_json::from_str(
        &review(
            &f.session,
            &f.home,
            &f.base.join("preview"),
            &selection.to_string(),
        )
        .unwrap(),
    )
    .unwrap();
    let mut spec = json!({"selection":selection,"manifest_hash":preview["manifest_hash"],"project_id":null,"revision_id":null,"placement":null,"overlay_name":"Voice"});
    assert!(apply(&f.session, &f.home, &spec.to_string()).is_err());
    spec["project_id"] = json!(f.assembly.assembly.id());
    spec["revision_id"] = json!(f.assembly.revision_id);
    spec["placement"] = f.spec(DubbingMode::Replace, 1000, 2000)["placement"].clone();
    let adopted: Receipt =
        serde_json::from_str(&apply(&f.session, &f.home, &spec.to_string()).unwrap()).unwrap();
    assert_eq!(f.counts(), (2, 2, 0));
    assert!(adopted.revision_id > f.assembly.revision_id);
    f.assert_original();
    assert!(apply(&f.session, &f.home, &spec.to_string()).is_err());
    f.close();
}
