# Wave

[简体中文](README.md) · **English**

Wave is a non-destructive audio editor for macOS. Edit a sound in the waveform or spectrogram, or arrange dialogue, effects and music on a timeline and mix through inserts, sends and buses. A portable `.wave` project carries its media and edits. Legacy `.echo` projects can be opened and saved as Wave projects.

[GitHub Releases](https://github.com/glenzli/wave/releases) · [Project and audio processing design](ROADMAP.md)

![Wave's multitrack timeline with a mixer showing the dialogue track's high-pass filter, compressor, bus output and send](docs/screenshots/multitrack.png)

## Editing and mixing

- **Waveform and spectrogram** support time selections, trims, mute, clip gain, fades, spectral repair and click removal.
- **Multitrack arrangement** supports up to 32 tracks, 8 buses and 1024 clips. Split and crossfade clips, add markers and edit gain envelopes. Shift-drag the ruler or enter exact times to select a passage for looped audition, a named range or mixdown.
- **Mixing** supports ordered high-pass, EQ, compressor and reverb inserts on tracks and buses, plus post-fader sends. Preview and export share the mixer. Delivery formats include WAV, FLAC, MP3 and AAC.
- **Recording** offers input selection, metering and pause. Audition a take, then keep it as a source or place it on the selected track.

![Wave's single-source waveform editor with a source rail and trim, fade and gain controls](docs/screenshots/waveform.png)

## AI assistance

The conversation panel uses a signed-in local Codex or Gemini CLI. Ask for edits based on the current media, selection and arrangement, review the proposal in Wave, and undo an accepted group in one step. External Codex can also propose timeline edits through MCP. The conversation receives bounded editing context and waveform values, with transcript text added on request.

A compatible local Infer Runtime with a Wave grant enables transcription, speech restoration, denoising, vocal separation, narration and sound effects. Audition processed selections, keep them as new sources, or place them back at the original time. OpenAI Sound is an optional generation source that uses a separately authorized Codex subscription and receives the prompt and settings for that request. Vox dubbing can be reviewed before overlay, replacement or insertion on the timeline.

## Try Wave or build from source

The first preview targets Apple Silicon on macOS 26 or later. See the [release notes](https://github.com/glenzli/wave/releases) for downloads and signing status. Editing, mixing and export run locally in Wave. The optional AI features use the tools and permissions you configure.

Source builds require the macOS command-line developer tools, Rust 1.96 or later, Qt 6.11, FFmpeg, CMake, Ninja and `pkg-config`.

```sh
./scripts/build_and_promote_debug.sh
./scripts/run_debug.sh
```

The source tree includes a pinned [Infer Runtime Rust client snapshot](vendor/infer-runtime/README.md). At runtime, Wave connects to the user's local service.

## License

Wave inherits Echo's MIT license. See [LICENSE](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md).
