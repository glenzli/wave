use super::*;
use echo_domain::AssemblyMaster;

fn wav(path: &Path, frames: u64, sample: i16) {
    let mut output = hound::WavWriter::create(
        path,
        hound::WavSpec {
            channels: 2,
            sample_rate: 48_000,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        },
    )
    .unwrap();
    for frame in 0..frames {
        let value = if frame % 111 > 55 { sample } else { -sample };
        output.write_sample(value).unwrap();
        output.write_sample(value).unwrap();
    }
    output.finalize().unwrap();
}

struct Fixture {
    _root: tempfile::TempDir,
    home: PathBuf,
    preview: PathBuf,
    session: LibrarySession,
    saved: SoundAssemblyRevision,
}

impl Fixture {
    fn new() -> Self {
        let root = tempfile::tempdir().unwrap();
        let input = root.path().join("original.wav");
        wav(&input, 4 * 48_000, 733);
        let working = root.path().join("wave");
        let asset = crate::editor_session::import(&working, &input)
            .unwrap()
            .parse()
            .unwrap();
        let session = crate::editor_session::open(&working).unwrap();
        let track = AssemblyTrack::new(
            AssemblyTrackId::new(),
            "Dialogue".into(),
            0,
            0,
            false,
            false,
            vec![
                AssemblyClip::new(
                    AssemblyClipId::new(),
                    asset,
                    0,
                    0,
                    4000,
                    0,
                    0,
                    0,
                    0,
                    0,
                    FadeCurve::Linear,
                    FadeCurve::Linear,
                    false,
                )
                .unwrap(),
            ],
        )
        .unwrap();
        let doc = SoundAssembly::new(
            SoundAssemblyId::new(),
            "Timing fixture".into(),
            AssemblyMaster::standard(),
            vec![track],
        )
        .unwrap();
        let saved = session
            .catalog
            .with_transaction(|tx| echo_catalog::record_sound_assembly(tx, &doc, now_millis()))
            .unwrap();
        let home = root.path().join("tasks");
        let preview = root.path().join("review");
        fs::create_dir(&preview).unwrap();
        Self {
            _root: root,
            home,
            preview,
            session,
            saved,
        }
    }

    fn call(&self, action: &str, spec: Value) -> Result<Value> {
        let result = command(
            &self.session,
            &self.home,
            &self.preview,
            action,
            &spec.to_string(),
            &RhythmCueCancel::default(),
        )?;
        decode(&result)
    }

    fn spec(&self, extra: Value) -> Value {
        let mut spec =
            json!({"project_id":self.saved.assembly.id(),"revision_id":self.saved.revision_id});
        spec.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        spec
    }

    fn create(&self) -> (String, PathBuf) {
        let result = self.call("create", self.spec(json!({
            "title":"Original cue","brief":"Quiet score under the interview","start_ms":1000,"end_ms":2000
        }))).unwrap();
        let id = result["request"]["request_id"].as_str().unwrap().to_owned();
        let folder = self.home.join(&id);
        wav(&folder.join("reference.wav"), 48_000, 550);
        self.call(
            "publish",
            self.spec(json!({"request_id":id,"include_reference":true})),
        )
        .unwrap();
        (id, folder)
    }

    fn refresh(&mut self) {
        self.saved = self
            .session
            .catalog
            .with_transaction(|tx| -> Result<_> {
                Ok(echo_catalog::latest_sound_assembly(tx, self.saved.assembly.id())?.unwrap())
            })
            .unwrap();
    }

    fn save(&mut self, document: Value) {
        let document: SoundAssembly = serde_json::from_value(document).unwrap();
        self.saved = self
            .session
            .catalog
            .with_transaction(|tx| echo_catalog::record_sound_assembly(tx, &document, now_millis()))
            .unwrap();
    }
}

fn publish_take(folder: &Path, id: &str, amplitude: i16) -> PathBuf {
    let take = format!("take-{}", Uuid::new_v4());
    let take_folder = folder.join(&take);
    fs::create_dir(&take_folder).unwrap();
    let score = b"{\"name\":\"Original score\"}";
    fs::write(take_folder.join("score.rhythm"), score).unwrap();
    let stem = take_folder.join("track-01.wav");
    wav(&stem, 48_000, amplitude);
    let raw = fs::read(folder.join("request.json")).unwrap();
    let manifest = json!({
        "schema":"rhythm.wave-audio/1","request_id":id,"request_sha256":protocol::sha(&raw),
        "title":"Original cue","sample_rate_hz":48000,"channels":2,"frames":48000,
        "tracks":[{"id":"score-instrument","name":"Piano","file":"track-01.wav","sha256":protocol::sha(&fs::read(&stem).unwrap())}],
        "source":{"score_file":"score.rhythm","score_sha256":protocol::sha(score),"first_bar":0,"bar_count":1,
            "tempo_bpm":120,"meter_numerator":2,"meter_denominator":4}
    });
    fs::write(take_folder.join("rhythm-audio.json"), manifest.to_string()).unwrap();
    fs::write(
        folder.join("latest.json"),
        json!({"manifest":format!("{take}/rhythm-audio.json")}).to_string(),
    )
    .unwrap();
    stem
}

#[test]
fn music_grid_requires_the_original_whole_stem_placement() {
    let mut fixture = Fixture::new();
    let (id, directory) = fixture.create();
    let stem = publish_take(&directory, &id, 800);
    let path = stem.with_file_name("rhythm-audio.json");
    let mut manifest: Value = decode(&fs::read_to_string(&path).unwrap()).unwrap();
    manifest["request_id"] = Value::Null;
    manifest["request_sha256"] = Value::Null;
    fs::write(&path, manifest.to_string()).unwrap();
    let selection = fixture.spec(json!({"standalone_path": path, "start_ms": 0}));
    let reviewed = fixture.call("review", selection.clone()).unwrap();
    fixture
        .call(
            "apply",
            json!({"selection":selection, "manifest_hash":reviewed["manifest_hash"]}),
        )
        .unwrap();
    fixture.refresh();
    assert_eq!(
        fixture.call("edit_grid", fixture.spec(json!({}))).unwrap()["grid"],
        Value::Null
    );

    let mut doc = serde_json::to_value(&fixture.saved.assembly).unwrap();
    doc["tracks"].as_array_mut().unwrap().remove(0);
    fixture.save(doc.clone());
    let grid: MusicGrid = serde_json::from_value(
        fixture.call("edit_grid", fixture.spec(json!({}))).unwrap()["grid"].clone(),
    )
    .unwrap();
    assert_eq!(grid.boundary(1), Some(0));
    assert_eq!(grid.boundary(2), Some(1000));
    let fractional_bars = MusicGrid {
        first_bar: 3,
        bar_count: 8,
        tempo_bpm: 92,
        meter_numerator: 4,
        meter_denominator: 4,
    };
    assert_eq!(fractional_bars.boundary(4), Some(2609));
    assert_eq!(fractional_bars.boundary(5), Some(5217));
    assert_eq!(fractional_bars.boundary(11), Some(20_870));
    doc["tracks"][0]["clips"][0]["timelineStartMillis"] = json!(10);
    fixture.save(doc);
    assert_eq!(
        fixture.call("edit_grid", fixture.spec(json!({}))).unwrap()["grid"],
        Value::Null
    );
}

#[test]
fn adopts_one_cue_and_swaps_only_the_stem_on_the_next_version() {
    let mut fixture = Fixture::new();
    let original = fixture.saved.assembly.tracks()[0].clone();
    let (id, directory) = fixture.create();
    let first = publish_take(&directory, &id, 800);
    let selection = fixture.spec(json!({"request_id":id}));
    let reviewed = fixture.call("review", selection.clone()).unwrap();
    assert_eq!(
        reviewed["document"]["tracks"][1]["clips"][0]["timelineStartMillis"],
        1000
    );
    assert_ne!(reviewed["sources"][0]["path"], json!(first));
    fixture
        .call(
            "apply",
            json!({"selection":selection,"manifest_hash":reviewed["manifest_hash"]}),
        )
        .unwrap();
    fixture.refresh();
    assert_eq!(fixture.saved.assembly.tracks()[0], original);
    let tasks = fixture.call("list", fixture.spec(json!({}))).unwrap();
    assert_eq!(tasks["tasks"][0]["status"], "applied");
    assert_eq!(tasks["tasks"][0]["latest_hash"], reviewed["manifest_hash"]);
    let mut mix = serde_json::to_value(&fixture.saved.assembly).unwrap();
    mix["tracks"][1]["gainCentibels"] = json!(-340);
    mix["tracks"][1]["clips"][0]["fadeInMillis"] = json!(170);
    fixture.save(mix);
    assert!(
        fixture
            .call("review", fixture.spec(json!({"request_id":id})))
            .is_err()
    );

    let old = fixture.saved.assembly.tracks()[1].clips()[0].clone();
    publish_take(&directory, &id, 1150);
    let tasks = fixture.call("list", fixture.spec(json!({}))).unwrap();
    assert_eq!(tasks["tasks"][0]["status"], "return_available");
    let selection = fixture.spec(json!({"request_id":id}));
    let revised = fixture.call("review", selection.clone()).unwrap();
    assert_eq!(revised["replaces_cue"], true);
    fixture
        .call(
            "apply",
            json!({"selection":selection,"manifest_hash":revised["manifest_hash"]}),
        )
        .unwrap();
    fixture.refresh();
    let track = &fixture.saved.assembly.tracks()[1];
    let clip = &track.clips()[0];
    assert_eq!(clip.id(), old.id());
    assert_ne!(clip.asset_id(), old.asset_id());
    assert_eq!(track.gain_centibels(), -340);
    assert_eq!(clip.fade_in_millis(), 170);
    assert_eq!(fixture.saved.assembly.tracks()[0], original);

    let mut moved = serde_json::to_value(&fixture.saved.assembly).unwrap();
    moved["tracks"][1]["clips"][0]["timelineStartMillis"] = json!(1300);
    moved["tracks"][1]["clips"][0]["sourceStartMillis"] = json!(200);
    moved["tracks"][1]["clips"][0]["sourceEndMillis"] = json!(950);
    fixture.save(moved);
    publish_take(&directory, &id, 1440);
    let selection = fixture.spec(json!({"request_id":id}));
    let edited = fixture.call("review", selection.clone()).unwrap();
    assert_eq!(edited["start_ms"], 1300);
    assert_eq!(edited["end_ms"], 2050);
    fixture
        .call(
            "apply",
            json!({
                "selection":selection, "manifest_hash":edited["manifest_hash"]
            }),
        )
        .unwrap();
    fixture.refresh();
    let clip = &fixture.saved.assembly.tracks()[1].clips()[0];
    assert_eq!(clip.id(), old.id());
    assert_eq!(clip.timeline_start_millis(), 1300);
    assert_eq!(clip.source_start_millis(), 200);
    assert_eq!(clip.source_end_millis(), 950);
    assert_eq!(clip.fade_in_millis(), 170);

    let mut split = serde_json::to_value(&fixture.saved.assembly).unwrap();
    let mut right = split["tracks"][1]["clips"][0].clone();
    right["id"] = json!(AssemblyClipId::new());
    right["timelineStartMillis"] = json!(2050);
    split["tracks"][1]["clips"]
        .as_array_mut()
        .unwrap()
        .push(right);
    fixture.save(split);
    publish_take(&directory, &id, 1660);
    assert!(
        fixture
            .call("review", fixture.spec(json!({"request_id":id})))
            .unwrap_err()
            .message
            .contains("split or copied")
    );
}

#[test]
fn cancelled_review_and_altered_audition_bytes_do_not_admit_stems() {
    let fixture = Fixture::new();
    let (id, folder) = fixture.create();
    publish_take(&folder, &id, 835);
    let selection = fixture.spec(json!({"request_id":id}));
    let cancel = RhythmCueCancel::default();
    cancel.cancel();
    let cancelled = command(
        &fixture.session,
        &fixture.home,
        &fixture.preview,
        "review",
        &selection.to_string(),
        &cancel,
    );
    assert!(cancelled.unwrap_err().message.contains("cancelled"));
    assert_eq!(fs::read_dir(&fixture.preview).unwrap().count(), 0);

    let reviewed = fixture.call("review", selection.clone()).unwrap();
    let snapshot = Path::new(reviewed["sources"][0]["path"].as_str().unwrap());
    let mut bytes = fs::read(snapshot).unwrap();
    bytes[64] ^= 1;
    fs::write(snapshot, bytes).unwrap();
    assert!(
        fixture
            .call(
                "apply",
                json!({
                    "selection":selection,"manifest_hash":reviewed["manifest_hash"]
                })
            )
            .unwrap_err()
            .message
            .contains("auditioned Rhythm stem changed")
    );
    let tasks = fixture.call("list", fixture.spec(json!({}))).unwrap();
    assert_eq!(tasks["tasks"][0]["status"], "return_available");
}

#[test]
fn a_published_cue_survives_mix_edits_and_rechecks_placement_and_revision() {
    let mut fixture = Fixture::new();
    let (id, folder) = fixture.create();
    publish_take(&folder, &id, 820);
    let old_selection = fixture.spec(json!({"request_id":id}));
    let old_review = fixture.call("review", old_selection.clone()).unwrap();

    let mut mix = serde_json::to_value(&fixture.saved.assembly).unwrap();
    mix["tracks"][0]["gainCentibels"] = json!(-420);
    fixture.save(mix.clone());
    let entry = fixture.call("list", fixture.spec(json!({}))).unwrap()["tasks"][0].clone();
    assert_eq!(entry["status"], "return_available");
    assert_eq!(entry["mix_changed"], true);
    fixture
        .call("launch", fixture.spec(json!({"request_id":id})))
        .unwrap();
    assert!(
        fixture
            .call(
                "apply",
                json!({
                    "selection":old_selection,"manifest_hash":old_review["manifest_hash"]
                })
            )
            .is_err()
    );

    let mut shifted = mix.clone();
    shifted["tracks"][0]["clips"][0]["timelineStartMillis"] = json!(100);
    fixture.save(shifted);
    let entry = fixture.call("list", fixture.spec(json!({}))).unwrap()["tasks"][0].clone();
    assert_eq!(entry["status"], "stale");
    assert!(
        fixture
            .call("review", fixture.spec(json!({"request_id":id})))
            .is_err()
    );
    assert!(
        fixture
            .call("launch", fixture.spec(json!({"request_id":id})))
            .is_err()
    );

    fixture.save(mix);
    let selection = fixture.spec(json!({"request_id":id}));
    let review = fixture.call("review", selection.clone()).unwrap();
    assert_eq!(review["document"]["tracks"][0]["gainCentibels"], -420);
    fixture
        .call(
            "apply",
            json!({"selection":selection,"manifest_hash":review["manifest_hash"]}),
        )
        .unwrap();
    fixture.refresh();
    assert_eq!(fixture.saved.assembly.tracks()[0].gain_centibels(), -420);
    assert_eq!(fixture.saved.assembly.tracks().len(), 2);
}

#[test]
fn rejects_unreviewed_or_tampered_returns_and_oversized_pointer_paths() {
    let fixture = Fixture::new();
    let (id, directory) = fixture.create();
    let guide: Value =
        decode(&fs::read_to_string(directory.join("request.json")).unwrap()).unwrap();
    assert_eq!(guide["reference"]["frames"], 48_000);
    assert_eq!(
        guide["reference"]["sha256"],
        protocol::sha(&fs::read(directory.join("reference.wav")).unwrap())
    );
    let first = publish_take(&directory, &id, 800);
    let selection = fixture.spec(json!({"request_id":id}));
    let mut corrupted = fs::read(&first).unwrap();
    corrupted[100] ^= 1;
    fs::write(&first, corrupted).unwrap();
    assert!(fixture.call("review", selection.clone()).is_err());

    publish_take(&directory, &id, 850);
    let reviewed = fixture.call("review", selection.clone()).unwrap();
    publish_take(&directory, &id, 1000);
    assert!(
        fixture
            .call(
                "apply",
                json!({"selection":selection,"manifest_hash":reviewed["manifest_hash"]})
            )
            .is_err()
    );
    fs::write(
        directory.join("latest.json"),
        br#"{"manifest":"../rhythm-audio.json"}"#,
    )
    .unwrap();
    assert!(fixture.call("review", selection).is_err());
}
