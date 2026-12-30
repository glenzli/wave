# Wave

[简体中文](README.md) · **English**

Wave is a non-destructive audio editor. Edit a sound in the waveform or spectrogram, or arrange dialogue, effects and music on a timeline and mix through inserts, sends and buses. A portable `.wave` project carries its media and edits. Legacy `.echo` projects can be opened and saved as Wave projects.

[GitHub Releases](https://github.com/glenzli/wave/releases) · [Project and audio processing design](ROADMAP.md)

![Wave's multitrack timeline with a mixer showing the dialogue track's high-pass filter, compressor, bus output and send](docs/screenshots/multitrack.png)

## Editing and mixing

- **Waveform and spectrogram** support time selections, trims, mute, clip gain, fades, spectral repair and click removal.
- **Multitrack arrangement** supports up to 32 tracks, 8 buses and 1,024 clips. Split and crossfade clips, add markers and edit gain envelopes. Select clips in the project overview and zoom in to see waveform and fade detail. Audition and apply pitch-preserving clip speed changes from 50% to 200%. When you drop a clip during playback, the mix resumes from the current playback position. You can seek while audio buffers, and the playhead shows the latest destination immediately. Shift-drag the ruler or enter exact times to select a range for looped audition, a marker or export.
- **Video reference** can use the video you opened. Its docked viewer follows the waveform or multitrack playhead for editing sound and aligning dialogue to picture.
- **Mixing** supports EQ, dynamic EQ, sidechain compression, delay, reverb and other inserts on tracks and buses, plus post-fader sends. Monitor short-term and integrated LUFS and true peak while mixing, and level-match A/B auditions. Preview and export share the mixer. Delivery formats include WAV, FLAC, MP3 and AAC.
- **Delivery** includes presets for a WAV master, FLAC archive and AAC review copy. A complete package renders a master, bus and direct outputs, per-track WAVs and a manifest in parallel in the background. Files share the start, frame count and project revision selected for export. The inspector shows the master's integrated loudness and true peak. Keep auditioning, editing, undoing and saving during export. Later edits take effect on the next export.
- **Recording** offers input selection, metering and pause. Audition a take, then keep it as a source or place it on the selected track.

![Wave's single-source waveform editor with a source rail and trim, fade and gain controls](docs/screenshots/waveform.png)

## AI assistance

The conversation panel uses a signed-in local Codex or Gemini CLI. Ask for edits based on the current media, selection and arrangement, review the proposal in Wave, and undo an accepted group in one step. External Codex can also propose timeline edits through MCP. The conversation receives bounded editing context and waveform values, with transcript text added on request.

Dialogue repair uses locally measured short-term levels and quiet passages to propose gain changes and denoising for multiple ranges in one take. A/B each range in the full mix, then audition the checked proposals together. In a batch audition, you can jump to a repair while A/B switches. Apply them in one action and save the adopted ranges with the project. Saving a review keeps the pending proposal, checked repairs, last batch cue, and completed mix impact measurement. After editing other clips outside the repair ranges, return to the conversation to review the current mix.

For a scene transition from behind a wall into a room, ask the conversation to propose changes to dialogue, ambience and reverb together. Compare the full mixes and jump to affected effect tails beyond the audition window.

Select a time range within a clip and ask the assistant to replace it in place with imported project material or with an effect or ambience generated through authorized OpenAI Sound access. Compare both versions and their joins in the full mix, then apply or undo the replacement in one step. The saved project carries the audio you auditioned.

A compatible local Infer Runtime with a Wave grant enables transcription, speech restoration, denoising, vocal separation, narration and sound effects. Audition processed selections, keep them as new sources, or place them back at the original time. OpenAI Sound is an optional generation source that uses a separately authorized Codex subscription and receives the prompt and settings for that request.

## Scoring and dubbing with Rhythm and Vox

- Ask for an original cue in the Wave conversation. Confirm the brief and range, then send them to a Rhythm build that supports Wave cues. You can include a local timing mix for a range of up to 20 minutes. Rhythm returns stems tied to a score snapshot. Compare the current mix with the candidate in Wave and adopt the stems as editable tracks. Updating the cue in place keeps its Wave faders, routing and clip fades.
- Request full-programme dubbing or a dialogue pickup from the Wave conversation. Vox can play a local timing mix. The guide for a replacement can omit the dialogue being replaced. Audition the returned voice on its own or in the Wave mix, then overlay, replace or insert it. Vox can also send an independent voice result to Wave.
- The multitrack toolbar opens Rhythm cues and Vox dubbing directly. You can import a standalone Rhythm stem manifest at the playhead. Each adoption is one undoable Wave edit, and the adopted audio travels with the `.wave` project.
- Rhythm stems aligned from the start of the project can be recut to a target duration from the conversation. All stems share the same bar cuts. Keep designated downbeats and the ending, then audition the joins before applying the cut.

## Try Wave or build from source

Download the DMG for Apple silicon on macOS 26 or later from the [Wave 0.3.0 release](https://github.com/glenzli/wave/releases/tag/v0.3.0). Check the download against the published SHA-256 checksum, open the disk image and drag Wave into Applications. The app is ad hoc signed and the package has no Apple notarization. The source build commands below produce a Debug build for local use.

To get started, import audio, switch to the multitrack workspace and save a `.wave` project. Choose a master or complete delivery in the export dialog. The progress display identifies the revision being rendered. Editing, mixing and export run locally in Wave. Optional AI features use the local tools and permissions you configure.

General source build prerequisites include Rust 1.96 or later, Qt 6.11, FFmpeg, CMake, Ninja and `pkg-config`. The verified macOS build steps below also require the macOS command-line developer tools.

```sh
./scripts/build_and_promote_debug.sh
./scripts/run_debug.sh
```

Wave uses Qt Quick for the interface, Rust and SQLite for project data, a C++ engine for real-time mixing and offline rendering, and FFmpeg for audio formats. The source tree includes a pinned [Infer Runtime Rust client](vendor/infer-runtime/README.md) for connecting to the local service.

## License

Wave inherits Echo's MIT license. See [LICENSE](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md).
