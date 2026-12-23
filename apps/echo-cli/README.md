# Wave CLI

This is the original Echo application's operator CLI. Its headless editing
service shares the existing private editor session, complete saved AdjustmentGraph,
CAS/receipt and export-publication services. Audio is rendered by the same native
`AudioExporter` as the desktop. It does not yet expose the full desktop product.

## Desktop → CLI coverage

| Desktop responsibility | Current CLI entry | Boundary / remaining gap |
| --- | --- | --- |
| Probe and waveform | `probe FILE --json`, `waveform CACHE FILE` | Real native decode; waveform's existing output is human-readable |
| Single-source editing | `edit run` → `snapshot`, `validate`, `preview`, `apply` | Gain, source trim, linear global fades, low cut, six-band parametric EQ and complete source-ordered segments; complete saved graph is preserved |
| Restoration, dynamics, space/VFX, effect masks, spectral working copies | Saved snapshots, validation, apply and handoff preserve them | New CLI rendering returns `unsupported_graph`; full native graph projection is pending |
| Saved versions | CAS base + atomic append/receipt; resume same session | Known-control reversal can append another edit; arbitrary history listing/restore is pending |
| Independent projects | New audio session; pinned `.echo` intake; `handoff` | Single-source saved projects; live GUI stores/drafts and assemblies cannot be attached |
| Export / delivery settings | `export` with optional `profile`; linked encoder discovery | New WAV PCM16/PCM24/float32, FLAC24, MP3 or M4A AAC; native rate/channel conversion, verified candidate and durable publication recovery |
| Cancellation / retry | Per-render `timeout_ms`; exact durable request replay | Cooperative deadline; no hard I/O timeout, async cancellation API or handoff cancellation |
| Library import/browse/scan/jobs | `init`, `import`, `list`, `add-root`, `roots`, `scan`, `jobs` | Existing operator commands; scan analysis needs Infer when jobs require it |
| Library collections, ratings, materials, recipes | Not exposed | Existing desktop services remain the owners |
| Batch editing/export | Not exposed | Caller may manage independent sessions; this is not a persisted batch-job API |
| Multitrack assembly and mix | Not exposed | Existing native mixer and desktop services are retained |
| AI transcription / semantic search | `transcribe`, `semantic-search`; scan analysis | Real Infer SDK path; unavailable runtime fails explicitly, no fabricated result |
| Playback, live devices, GUI undo/drafts | Not exposed | Saved-state CLI is independent of the GUI and starts no device |

`wave-cli capabilities` emits versioned coverage JSON without discovering Infer,
reading credentials, opening a Catalog or creating a session. Add `--check-infer`
for an explicit read-only Core contract check through the official SDK. An optional
`--endpoint` is a development override. `core_compatible` proves only the Core
contract: it does not prove any model/capability is ready and creates no inference
job. A missing/incompatible runtime is reported under `infer.state=unavailable`
with a classified error. CPU editing never requires that check.

## Headless editing

```sh
wave-cli edit capabilities
wave-cli edit run --session /absolute/new-session --input /absolute/source.wav
wave-cli edit run --session /absolute/existing-tool-session --resume
wave-cli edit run --session /absolute/another-new-session \
  --project /absolute/saved.echo --project-hash EXACT_BLAKE3_OF_PROJECT_BYTES
```

Command-line relative paths are resolved once; the Rust service never changes
the process working directory. New session roots must not exist and their parent
must already exist. Resume accepts only marked tool sessions, never an ordinary
GUI/Library store. Startup failures emit versioned JSON and a nonzero exit status;
an interrupted import may leave its new private root for inspection. Use another
fresh root for retry; do not delete unrelated directories to recover.

The service emits a `ready` line containing a byte-verified `snapshot`. Send one
JSON object per line; stdout contains only JSON. Every request is bounded to
65536 bytes (64 KiB, including complete 128-segment snapshots). Malformed UTF-8/JSON, duplicate/unknown fields and oversized lines
return an error while preserving the stream for subsequent requests. EOF or
`quit` closes the process and preserves the saved session. Argument/help errors
are handled by Clap before this protocol starts.

1. Copy the entire `snapshot.base` (session, asset, Original BLAKE3, revision and
   graph BLAKE3). A new source/project import has a new session identity.
2. Send `validate` or `preview` with that base and absolute `gain_centibels`.
   The historical field uses **100 integer units per dB**: `-600` means `-6 dB`.
   Optional trim uses absolute Original milliseconds; omitted trim/fades are
   preserved. Fade lengths must fit inside the trim. A validate success checks
   the complete saved graph but does not promise the headless renderer supports it.
3. Review the preview, then send `apply` with a fresh `request_key`, the same base
   and controls, and optional `expected_graph_hash_blake3` copied from validation
   or preview. This guards against changing parameters, including low cut/EQ and segments, after review. Apply is an
   explicit saved revision; it does not render.
4. Exit and resume if desired. Send `export` with the saved base, a fresh key and
   an absolute new destination matching the delivery profile extension (default `.wav`). Use `handoff` with a new `.echo` destination
   to create a saved project that the GUI can open independently.

`segments` is optional on `validate`, `preview` and `apply`. Copy the complete
array from `snapshot.edit_context.current_controls.segments`, then modify it.
An explicit array replaces the entire timeline; omission preserves saved rows.
Every row requires all nine fields:

```json
{"source_start_millis":0,"source_end_millis":1000,"state":"audible",
 "gain_centibels":0,"fade_in_millis":0,"fade_out_millis":0,
 "fade_in_curve":"linear","fade_out_curve":"linear","gap_after_millis":0}
```

Rows remain in Original source order and continuously cover the effective trim,
with 1–128 nonempty intervals. `state` is `audible`, `muted` (duration retained,
zero source signal) or `hidden` (source duration removed). Inserted silence is
`gap_after_millis`, 0–3600000, including gaps after hidden and final rows.
All-hidden with a positive gap is valid; completely empty output is rejected.
Segment gain uses 100 integer units per dB, range -2400..1200. Per-row fades fit
the source interval and independently select `linear`, `smooth` or `equal_power`.
Hidden/muted row parameters are still validated. The existing native plan adds
up to 5 ms of join smoothing; global fades remain anchored to the Original trim
edges, separately from segment fades. Unknown/duplicate fields are rejected.

Submit a changed trim and its complete replacement segments together: the domain
validates the final graph once. Changing trim alone preserves authored rows and
rejects incompatible coverage, masks or freeze anchors. Tone/gain edits also
preserve rows. Saved project handoff, reopen and exports retain their full values.
Preview and apply use the same reviewed graph hash; the publication owner checks
the proposed output duration before publishing new segmented jobs. Delivery
resampling may round the final frame by one; codec padding remains outside the
PCM evidence. Historical request bytes and pending receipts without segments
remain compatible. Durable receipt payloads stay bounded at 128 KiB, enough for
complete 128-region recovery jobs. This supports one source; reordering, clip
duplication, external media and multitrack assemblies are separate capabilities.

Low cut and EQ are optional on `validate`, `preview` and `apply`, and are
rendered from the saved graph on `export`. `low_cut_hertz` is an integer: `0`
bypasses it, and `20..240` enables the engine's second-order high-pass filter.
Omitting it preserves the saved value.

`equalizer` replaces one complete six-band snapshot: `{ "enabled": true,
"bands": [...] }`. Copy the current value from
`snapshot.edit_context.current_controls.equalizer`, then modify the desired band.
Every band requires `enabled`, `filter_kind` (`bell`, `low_shelf`, `high_shelf`
or `notch`), `frequency_hertz` (`20..20000`), `q_hundredths` (`10..2000`) and
`gain_centibels` (`-1200..1200`). The gain scale is 100 integer units per dB,
and Q is `q_hundredths / 100`. Band order is stable. Disabling the EQ bypasses
processing while retaining its parameters; even disabled parameters are validated.
Omitting EQ preserves the entire saved snapshot. Unknown/duplicate nested fields
and any band count other than six are rejected atomically.

For example, with `snapshot` set to the service's `ready.snapshot`, construct a
preview request that removes rumble and reduces the existing 1 kHz bell by 6 dB:

```python
import copy, json
equalizer = copy.deepcopy(snapshot["edit_context"]["current_controls"]["equalizer"])
equalizer["enabled"] = True
equalizer["bands"][2].update(enabled=True, filter_kind="bell",
                            frequency_hertz=1000, q_hundredths=100, gain_centibels=-600)
request = {"command": "preview", "base": snapshot["base"],
           "gain_centibels": snapshot["edit_context"]["current_controls"]["gain_centibels"],
           "low_cut_hertz": 80, "equalizer": equalizer}
line = json.dumps(request) + "\n"  # send this line to the service's stdin
```

Review the returned audio. To save, send the same controls with `command=apply`,
a fresh `request_key` and the preview's `proposed_graph_hash_blake3` as
`expected_graph_hash_blake3`; then export using the saved base. This path uses
the existing native filters and effect chain, with no inference job.

`export` alone accepts a strict optional `profile`, for example:

```python
request = {"command": "export", "request_key": "delivery-flac", "base": saved_base,
           "destination": "/absolute/new-delivery.flac",
           "profile": {"format": "flac24", "sample_rate": 44100, "channels": 1}}
```

The required `format` is `wav_pcm16`, `wav_pcm24`, `wav_float32`, `flac24`,
`mp3` or `aac_m4a`. The extensions are `.wav`, `.flac`, `.mp3`, and `.m4a`;
a mismatched extension is rejected. `sample_rate` defaults to 48000 and accepts
44100/48000/96000 (MP3/AAC: 44100/48000). `channels` defaults to 2 and accepts
1/2. MP3/AAC optionally accept `bitrate_kbps` 128/192/256/320 (default 192);
lossless profiles reject that field. Precision is derived from the format,
not another independently supplied number. Unknown/duplicate profile fields
and noninteger numeric settings are rejected. Omission keeps historical
WAV PCM24/48000/stereo request hash bytes and pending-job recovery semantics.

Capability discovery queries the exact encoder in linked native FFmpeg without
opening media, a Catalog, or the network. Check each `delivery.formats` row's
`encoder_available`: a missing encoder returns `encoder_unavailable` before a
candidate or receipt is created. MP3 specifically uses `libmp3lame`.
This is encoder presence, not proof of a platform's complete export path.

Preview stays WAV PCM24/48000/stereo and rejects `profile`. Delivery settings do
not author a graph revision or change project processing precision: the existing
DSP runs at 48 kHz stereo, then native output resampling/downmix/encoding runs.
The receipt includes the effective profile; actual codec/container/rate/channels
and lossless bit depth are probed before publication and on pending recovery.
For MP3/AAC, `audio.frame_count`, loudness and true peak describe **pre-encoding
delivery PCM**. Decoded/container length can include encoder priming or packet
padding; container duration verification uses a bounded four-codec-frame allowance.
They do not certify decoded lossy loudness or an exact decoded-frame count.

```json
{"command":"snapshot"}
{"command":"capabilities"}
{"command":"quit"}
```

The full request-field contract is in the capabilities JSON. For keyed requests,
retry the **exact original request**, including its old base, to retrieve the same
durable receipt. Reusing a key with changed contents returns `request_key_conflict`.
A stale new request returns `base_conflict` with the current base; snapshot/review
again and choose a new key. Pending export/handoff blocks further authored edits;
retry that exact pending request before continuing. A returned `retain_candidate`
means recovery owns that file: do not remove it.

Qt's stdio host and this CLI retain the same OS lock on `.editor-host.lock` for
the full session lifetime, including bootstrap. The lock inode stays in the root
after exit; its existence alone does not indicate an owner. The CLI also refuses
an existing legacy Qt `session.lock`, without stealing it or guessing stale PIDs.
Close its host before resuming. A prior Qt binary must not concurrently attach a
CLI-owned root; cross-host write exclusion requires the updated Qt binary.

Export candidates are exclusively created next to the destination, validated by
the existing publication owner and linked without replacement. Original-path,
symlink and hard-link protection resolves project-relative media against the
project root. No GUI dependency, second SQLite writer or copied DSP implementation
is introduced. Complex saved graphs are rejected before a new render, not stripped
to fit the supported native projection; completed/prepared receipt replay still works.

## Build and validation

The CLI Cargo dependency path needs Rust **1.96**, a C++20 compiler, `pkg-config`,
and development headers/libraries for `libavformat`, `libavcodec`, `libavutil` and
`libswresample`. It does not require Qt, Apple frameworks, Metal, a display or an
Infer daemon. The official Infer client SDK remains a pinned source dependency
in `Cargo.lock`; building may need access to that exact dependency revision.
The linked FFmpeg build determines additional distribution obligations; Echo's
MIT source license is not a claim that every combined binary is MIT-only.

Keep artifacts outside the worktree and coordinate heavy work with other local
projects. With an assigned two-worker window:

```sh
CARGO_TARGET_DIR=../.wave-local-target/cli CARGO_BUILD_JOBS=2 \
  cargo build --locked -p wave-cli
python3 scripts/test_headless_editor.py \
  --cli ../.wave-local-target/cli/debug/wave-cli --output /absolute/new-evidence
```

The process regression uses synthetic 44.1 kHz mono audio, real preview/export,
analytic trim/fade/gain checks, CAS conflicts, cancellation cleanup, original
aliases, restart receipts and pinned project return. A named failure trigger in
the synthetic Catalog checks candidate retention and publication recovery across
a CLI restart; it does not author a business revision through SQLite. Pass `--desktop-app PATH`
to test both lock directions and compare actual Qt/CLI PCM. Optional `--gui`
plus `--blake3-command PATH` exercises isolated offscreen human-save-return.
`--performance` adds three bounded 60-second synthetic preview samples; it is
opt-in and does not establish production throughput. Unit tests adjacent to the
service also cover unsupported-effect rejection without Catalog changes. The
focused tone consumer below checks actual frequency response for low cut and all
four EQ shapes, bypass, reviewed edits, persistence/restart, exact receipts,
deadline cleanup, publication recovery, original aliases and saved-project return:

```sh
python3 scripts/test_headless_tone.py \
  --cli ../.wave-local-target/cli/debug/wave-cli --output /absolute/new-tone-evidence
```

Optional `--desktop-app PATH` compares actual Qt stdio and CLI PCM from the same
synthetic source and complete tone intent; it starts no GUI window or device.
It is a contract check, not a performance benchmark.

Mac and Linux executions are separate evidence. Do not claim Linux portability,
full desktop coverage or a passing build merely from this source-level design.


The delivery consumer exercises strict profile validation, actual formats/rates/
channels and every lossy bitrate, independent FFmpeg decoding/precision and
source-tag inspection, saved tone processing, CAS/key binding, deadline cleanup,
Original aliases, retained publication recovery, and project return:

```sh
python3 scripts/test_headless_delivery.py --mode cli \
  --cli ../.wave-local-target/cli/debug/wave-cli --output /absolute/new-delivery-evidence
python3 scripts/test_headless_delivery.py --mode interop \
  --cli ../.wave-local-target/cli/debug/wave-cli \
  --desktop-app /path/to/Echo.app/Contents/MacOS/Echo --output /absolute/new-interop-evidence
```

This requires `ffmpeg` and `ffprobe` executables as independent checks. The
interop mode compares all available formats' actual Qt/CLI decoded samples and
checks the shared host lock. Samples are bounded to three seconds and do not
run a benchmark. A build with missing encoders reports their unavailability;
this test does not replace FFmpeg or simulate a missing linked codec on a fully
featured build. Visible GUI, real AI calls, Windows execution, long-file/RF64
and power-loss recovery are separate validation tasks.

The bounded source-segment consumer exercises actual audio, all three row states,
all three fade curves, Original-coordinate mapping, gaps, 128 rows, atomic trim
replacement, CAS/review guards, cancellation, saved reopen/project return,
Original aliases and published-but-unrecorded recovery. Optional Qt uses stdio
without a visible window and compares actual PCM within the existing dither bound:

```sh
python3 scripts/test_headless_segments.py --cli /absolute/wave-cli \
  --output /absolute/new-proof-directory --desktop-app /absolute/Echo
```

All inputs are synthetic. Process timings are functional diagnostics, not a
performance benchmark; the script starts no inference or live audio device.
