# echo-desktop-bridge

`echo-desktop-bridge` owns the long-lived services that Qt controllers consume
over the generated CXX ABI.

Start in [`src/lib.rs`](src/lib.rs) for the centralized wire declaration and
the `extern "Rust"` surface; [`src/session.rs`](src/session.rs) owns the
`LibrarySession` lifecycle (one catalog attachment per process). QML never
opens SQLite; every Library read flows through this crate.

`editor_session.rs` owns explicit audio intake into an isolated editing session.
It reuses the editing services while disabling scan roots and background Library
jobs. `editor_project.rs` owns portable `.echo` snapshots: project-owned resources
are streamed into SQLite, verified on reopen, and restored under relative paths.
Neither owner attaches the user's Library catalog.

[`editor_commands.rs`](src/editor_commands.rs) is the typed Rust consumer facade
for `wave-cli edit capabilities` and `wave-cli edit inspect --session <directory>`.
Version 1 exposes only saved identity and timing: each asset's recorded BLAKE3
hash and latest adjustment revision, plus active assembly revisions and their
exact pinned source identities. Durations are milliseconds; revision 0 means
an unadjusted Original. Recorded hashes are not a new source-byte verification.
This projection is not a complete adjustment or assembly document.

The explicit session must already exist, carry the independent-editor marker,
and use the exact supported Catalog schema. Catalog owns the read-only attachment
and rejects old/unknown schemas without initialization or migration. It also
rejects WAL headers and journal/WAL/SHM sidecars before SQLite attachment, avoiding
read-only SQLite's sidecar creation. Version 1 supports a quiescent rollback-journal
catalog; callers must not replace the file or change journal mode concurrently.
Errors are versioned JSON on stdout with a nonzero CLI exit status. No default
Library, transcripts, credentials, GUI drafts, audio preparation, or new publication
is involved; `apply`, `preview`, and `export` are not supported operations.

`inspect --diagnostics` adds saved trim/fade/gain controls and conservative
file-metadata observations through [`editor_commands/diagnostics.rs`](src/editor_commands/diagnostics.rs).
Only a source basename is returned; audio bytes are never read, hashed or decoded.
`present_unverified` means the observed size matches, including the case where
same-size content changed. Source observations occur after the Catalog snapshot.
A present `session.lock` is not proof of a live owner; absence grants no write
permission. GUI drafts and complete processing graphs remain outside this contract.

[`session/adjustment_publication.rs`](src/session/adjustment_publication.rs) owns
single-source compare-and-append saves. The current revision check and Catalog
append share one transaction; revision 0 means no saved adjustment. Qt acknowledges
the returned revision explicitly. Drafts keep their base outside undo snapshots,
retain edits across unrelated Catalog refreshes, and require explicit discard/reload
after a conflict. The Library editor keeps its latest-saved source projection
separate from Original Tape's revision-zero listening projection. Existing internal
unconditional publication remains a compatibility
entry, not a new consumer tool. These prerequisites do not advertise CLI preview,
apply, export, request-key idempotency, or ownership of an existing GUI session.

User-authored album lists and mutations cross the ABI as one explicit contract;
the Catalog keeps them separate from rebuildable smart-album candidates.

Sound Assembly uses the same boundary without leaking QML into SQLite. The
session creates Library-driven sequence or layered documents, validates and
appends immutable revisions, resolves every clip's exact Original and
adjustment revision for native preparation, rejects destinations that would
replace an Original, and records a verified mixdown plus source provenance
only after the output exists.

`session/sound_library.rs` owns collection membership, global/project material
intake, durable memory destinations, and explicit acceptance of completed mix
editions. `session/sound_assembly.rs` also owns project-scoped precision saves:
a clip processing revision and its parent project revision commit atomically,
without advancing the original recording's listening adjustment. Summary wires
identify recordings and mix memories explicitly; originals remain assets, while
accepted mix waveforms are indexed by export identity.

`session/source_disclosure.rs` accepts bounded user-declared source intervals with an expected
revision. Catalog history remains append-only and tied to immutable content hashes; wire
summaries distinguish AI processing from generation without certifying unmarked originals.
Source summaries also follow audible references of the exact retained assembly revision.
Independent projects keep the same declarations in their portable catalog without Library jobs.

`session/source_disclosure.rs` also prepares compact export comments and verifies their source-kind
union in the publication transaction. `RenderExportWire` carries the exact encoded comment;
`render_exports.rs` and the assembly session reject missing or changed declarations. Imported
file comments are projected by Catalog, while explicit user corrections remain append-only.

`editor_tools.rs` owns the separate saved-state-only `Echo --editor-stdio`
consumer. `editor_tools/protocol.rs` defines strict version-1 requests;
`editor_tools/publication.rs` owns verified candidates, no-clobber publication
and unresolved export recovery. It reuses private session intake, full
AdjustmentGraph projection, native AudioExporter, source-disclosure verification
and Catalog provenance. `echo-catalog::editor_tool_receipts` stores bounded,
namespaced tool identity, key/hash receipts and one pending export pointer; the
caller includes authored changes or final export provenance in the same
transaction. This is a persistent tool-owned one-source session, never a live
GUI attachment. Optional trim/fades, low cut and six-band EQ compose through the complete domain
validator, retain omitted controls and preserve legacy gain-only request hashes.
Strict tone DTOs reject unknown/duplicate nested fields and incomplete band arrays;
tone intent is included in reviewed graph hashes, CAS revisions and durable receipts.
Legacy pending jobs both without controls and without tone fields remain recoverable.
[The desktop contract](../../apps/desktop/README.md#private-single-source-stdio-tool)
describes operations, units, deadlines, resume and recovery limitations.

`editor_tools/handoff.rs` owns the durable publication of an independent saved
project copy for human continuation. It uses `editor_project`'s tool-only
candidate policy: clear only the tool metadata namespace in the copy, compact
its database, exclude exactly the preview cache subtree, and preserve normal
project resources. The GUI still opens a portable project in its own root;
ordinary GUI saves retain their existing replacement policy. The live tool
Catalog and receipts never transfer to the human editor.


`editor_tools/project_input.rs` owns exact saved-project intake into a fresh locked
tool root. It freezes and hashes an explicit package before reusing `editor_project`
extraction, rejects inherited tool authority and assembly history, validates the
complete saved source, then installs resources before the resumable Catalog.
`editor_tool_receipts` initializes the new identity and input-project digest in
one transaction. The final session reopens at its permanent root, and snapshots
preserve the input digest across process restarts. Existing GUI drafts remain
private; a consumer must explicitly select a saved project version for return.


The same `editor_tools/protocol.rs` capabilities describe both the standalone
discovery entry and in-session queries. `editor_tools.rs` owns dynamic edit
context and read-only `validate` through its existing complete graph constructor.
The optional apply review hash checks that constructor's result before its usual
atomic CAS/receipt transaction. `publication.rs` derives the preview graph hash
from the verified snapshot and actual native-job controls; the existing export
receipt schema and pending-recovery serialization retain legacy compatibility.


[`headless_editor.rs`](src/headless_editor.rs) is the public Rust host for
`wave-cli edit run`; it wraps private owners rather than exposing `LibrarySession`.
It admits a local audio file or pinned saved project into a new root, or resumes
a tool-owned root after a read-only preflight. Both CXX and Rust hosts retain
the same OS lock until the Catalog closes. The Rust host never changes cwd.
[`editor_tools/headless.rs`](src/editor_tools/headless.rs) handles only the native
candidate step: complete-graph admission, the existing AudioExporter bridge,
deadline accounting and delegation to the existing publication/recovery owner.
The narrower headless render capability is explicit and does not change Qt's
full graph projection. The older `editor_commands` inspection contract remains
read-only; `edit capabilities` adds a separate `headless` contract.
See the [CLI coverage matrix](../../apps/echo-cli/README.md) for current gaps.


[`editor_tools/delivery.rs`](src/editor_tools/delivery.rs) owns strict export-only
profiles, linked encoder discovery and actual probe verification. It delegates
settings validation/encoder selection to native `AudioExportProfile` and rendering
to `AudioExporter`; it adds no Catalog or DSP owner. Format-derived precision,
rate/channels and lossy padding policy accompany the profile in the existing
RenderJob and pending receipt. Omitted profiles serialize exactly as legacy jobs
and requests. Recovery validates saved options and the file without requiring an
encoder to reappear; completed receipts return before rendering/readiness checks.
Preview remains canonical. `publication.rs` verifies actual codec/container and
bit depth before no-clobber publication and retains the existing Original, inode,
CAS and atomic provenance/receipt rules. See the CLI delivery example and bounded
real consumer in [`scripts/test_headless_delivery.py`](../../scripts/test_headless_delivery.py).


The bridge enables serde_json's `float_roundtrip` parsing for durable JSON receipts.
This preserves native f32 meter values promoted to JSON f64 through Catalog reloads;
the actual Qt PCM16 path exposed a one-ULP replay drift without it. It changes no
request fields or stored schema. Adjacent receipt tests compare the original
payload exactly both immediately and after reopening; the real delivery consumer
also requires exact keyed responses rather than accepting a numeric tolerance.

[`editor_tools/timeline.rs`](src/editor_tools/timeline.rs) owns the strict named
tool projection of the existing source-edit domain. Every explicit segment
snapshot includes all nine fields; omissions preserve saved intent. The domain's
`with_source_edits` validates simultaneous trim/timeline replacement while keeping
the complete effect/mask graph. Request/job optionality preserves legacy hashes
and recovery. Both hosts accept 64 KiB request lines, sufficient for all 128 rows;
the existing Catalog receipt owner bounds durable payloads at 128 KiB.
Headless admission still compares the complete supported graph; segment curves
are supported, while unsupported global curves/effects/masks remain explicit.
Rust/CXX and Qt render the same proposed timeline through native SourceEditPlan.
Publication independently verifies new-job duration against delivery PCM frames
before publishing; prepared legacy replay retains its prior ordering. The actual
synthetic consumer is [`scripts/test_headless_segments.py`](../../scripts/test_headless_segments.py).

## Wave project conversation and local model processing

`assistant.rs` owns per-project history and live provider sessions.
`assistant/draft.rs` is the typed, bounded editing proposal contract;
`assistant/session.rs`, `assistant/agy.rs` and `assistant/agy_tools.rs`
connect actual local providers with restricted tools. `assistant/store.rs`
retains portable conversation history. Qt applies only validated proposals
through the existing draft and assembly owners.

`audio_edit.rs` owns the private, sample-aligned local audio editing contract.
The native renderer prepares a bounded selection; the core SDK validates
Runtime execution and candidate bytes. Acceptance rechecks source content and
the saved target revision, records verified provenance and publishes the
optional timeline revision in the same Catalog transaction.
