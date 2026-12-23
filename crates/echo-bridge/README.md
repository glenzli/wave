# echo-bridge

`echo-bridge` is the coarse-grained CXX boundary between Rust application
state and the C++20 audio engine (`cpp/echo-audio`).

## Source index

The generated CXX wire declaration stays centralized and auditable in
[`src/lib.rs`](src/lib.rs). Safe callers use the responsibility-named entry
points:

- [`src/waveform.rs`](src/waveform.rs) owns waveform pyramid extraction over
  the canonical mono mixdown;
- `probe` (in the facade) owns container/stream metadata inspection, including
  lossless bit depth (compressed/unknown precision is 0);
- [`src/render.rs`](src/render.rs) owns an exclusive candidate sink and cooperative
  deadline for the existing `AudioExporter` through `render_bridge.cpp`. Its
  control projection is gain/trim/linear-fades plus low cut, six-band EQ and
  source-ordered segments over the default graph. Stable integer tone parameters enter the existing native
  filters; this adapter owns no DSP coefficients. The caller
  owns complete-graph admission, Catalog semantics and no-clobber publication.
  `candidate` preserves canonical WAV defaults; `candidate_with_profile` delegates
  delivery conversion/encoding and profile validation to the existing native owner.
  `candidate_with_timeline` projects complete bounded Original-time segments
  into the existing SourceEditPlan before the same exporter. The historical
  candidate entry points keep their signatures and implicit identity timeline.
  `profile_available` checks the exact linked encoder without file/network access.
  Lossy frame counts/loudness/true peak describe delivery PCM before encoding, not
  decoded MP3/AAC samples; invalid profiles fail before opening the candidate.

On the native side, the public shim lives in
[`cxx_bridge.hpp`](../../cpp/echo-audio/src/bridge/cxx_bridge.hpp) and its
composition shim; the real engine behavior lives in the
[`decode.hpp`](../../cpp/echo-audio/include/echo/audio/decode.hpp) and
[`waveform.hpp`](../../cpp/echo-audio/include/echo/audio/waveform.hpp)
headers.

FFmpeg 8.x public headers carry no `extern "C"` guards; engine sources include
them only through
[`ffmpeg_include.hpp`](../../cpp/echo-audio/include/echo/audio/ffmpeg_include.hpp).
