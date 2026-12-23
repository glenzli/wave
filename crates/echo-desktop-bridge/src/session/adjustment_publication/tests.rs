use super::*;
use echo_catalog::{AssetRegistrationInput, RegisterAsset, register_asset};
use echo_domain::{AdjustmentEffects, ContentHash, FadeCurves};
use std::{
    path::PathBuf,
    sync::{Arc, Barrier},
};

struct Fixture {
    root: PathBuf,
    asset: AssetId,
}
impl Fixture {
    fn new() -> Self {
        let root = std::env::temp_dir().join(format!(
            "echo-adjustment-publication-{}",
            uuid::Uuid::now_v7()
        ));
        let session = crate::editor_session::open(&root).unwrap();
        let asset = session
            .catalog
            .with_transaction(|tx| {
                let (RegisterAsset::Created(asset) | RegisterAsset::Existed(asset)) =
                    register_asset(
                        tx,
                        &AssetRegistrationInput {
                            content_hash: ContentHash::new([0x52; 32]),
                            path: std::path::Path::new("media/synthetic.wav"),
                            size_bytes: 100,
                            codec: Some("pcm"),
                            duration_millis: Some(10000),
                            recorded_at_millis: None,
                            imported_at_millis: 1,
                        },
                    )?;
                Ok::<_, echo_catalog::CatalogError>(asset.id)
            })
            .unwrap();
        Self { root, asset }
    }
    fn open(&self) -> LibrarySession {
        crate::editor_session::open(&self.root).unwrap()
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.root).unwrap();
    }
}
fn graph(gain: i16) -> AdjustmentGraph {
    AdjustmentGraph::new(
        10000,
        250,
        9250,
        100,
        200,
        AdjustmentEffects::new(FadeCurves::linear(), gain, 0),
    )
    .unwrap()
}
fn latest(session: &LibrarySession, asset: AssetId) -> echo_catalog::AssetAdjustmentRevision {
    session
        .catalog
        .with_transaction(|tx| latest_adjustment_graph(tx, asset))
        .unwrap()
        .unwrap()
}

#[test]
fn stale_and_equal_content_writes_cannot_bypass_the_expected_base() {
    let fixture = Fixture::new();
    let first = fixture.open();
    let second = fixture.open();
    let base = first
        .publish_adjustment(fixture.asset, graph(-300), Some(0))
        .unwrap();
    let winner = second
        .publish_adjustment(fixture.asset, graph(-600), Some(base))
        .unwrap();
    for candidate in [graph(-900), graph(-600)] {
        let error = first
            .publish_adjustment(fixture.asset, candidate, Some(base))
            .unwrap_err();
        assert!(error.message.starts_with("[adjustment_revision_conflict]"));
        assert_eq!(latest(&second, fixture.asset).revision_id, winner);
        assert_eq!(latest(&second, fixture.asset).graph, graph(-600));
    }
    // Undo is a new append against the current base, never a jump to an old version.
    let restored = first
        .publish_adjustment(fixture.asset, graph(-300), Some(winner))
        .unwrap();
    assert!(restored > winner);
    let same = first
        .publish_adjustment(fixture.asset, graph(-300), Some(restored))
        .unwrap();
    assert_eq!(same, restored);
    drop(first);
    drop(second);
    assert_eq!(latest(&fixture.open(), fixture.asset).revision_id, restored);
}

#[test]
fn concurrent_connections_cannot_both_publish_from_the_same_base() {
    let fixture = Fixture::new();
    let left = fixture.open();
    let right = fixture.open();
    let asset = fixture.asset;
    let barrier = Arc::new(Barrier::new(2));
    let other = barrier.clone();
    let (a, b) = std::thread::scope(|scope| {
        let a = scope.spawn(move || {
            barrier.wait();
            left.publish_adjustment(asset, graph(-300), Some(0))
        });
        let b = scope.spawn(move || {
            other.wait();
            right.publish_adjustment(asset, graph(-600), Some(0))
        });
        (a.join().unwrap(), b.join().unwrap())
    });
    assert_eq!(usize::from(a.is_ok()) + usize::from(b.is_ok()), 1);
    let saved = latest(&fixture.open(), asset);
    assert_eq!(saved.revision_id, a.or(b).unwrap());
}
