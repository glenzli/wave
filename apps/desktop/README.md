# Wave desktop

Wave uses the independent editing shell over the inherited Rust Catalog and C++ audio engine. It owns private project workspaces and does not attach the Echo Library. The domain, bridge and DSP owners retain their upstream names to preserve the source and serialization contracts.

## Start and save

```sh
./scripts/build_and_promote_debug.sh
./scripts/run_debug.sh
./scripts/run_debug.sh --edit /absolute/input.wav
./scripts/run_debug.sh --project /absolute/project.wave
./scripts/run_debug.sh --project /absolute/legacy.echo
./scripts/run_debug.sh --vox-clip /absolute/result.json
```

Legacy projects open as private copies; saving requests a new .wave destination. The current Debug bundle is in `../.wave-local-build/current-debug/Wave.app`.

## Edit audio against locked picture

On macOS, opening a movie for audio editing gives you a **Video reference** button beside the source name. Click it to use that movie's picture. For a separate locked picture, choose **File → Open reference video…** and export the picture and audio from the same timeline start in your video editor. The muted picture sits above the inspector, mixer or AI conversation in Wave's right sidebar. It follows the waveform or multitrack playhead, including paused seeks. Collapse the picture to give the sidebar more room, or choose **Show reference video** to bring it back after closing the panel. The current editor window holds the reference. Export your audio or aligned stems from Wave for the video edit.

## Multitrack mixer

Open **Mixer** in the multitrack toolbar or **Open track mixer** in a track menu. The Track tab controls the strip's output, ordered inserts and post-fader sends. The Buses tab creates and edits returns, including their inserts, gain, pan and mute. Each bus feeds the master output. For a reverb return, add a reverb insert to a bus with wet mix at 100%, then set the desired send level on a track.

Projects support up to 32 tracks, 8 buses and 1024 clips. Routing and insert changes participate in project undo and save. Playback and export run the same C++ mixer. Track and bus faders and send levels update during playback.

Open **Volume automation** from the timeline or mixer and choose a track or bus. Add points at the playhead or double-click the curve. Drag a point or enter its time and fader offset for an exact edit. The curve follows project time and applies during playback, mixdown and stem export. Disable **Read automation** to bypass the curve while keeping its points. In **Project** scope the assistant can stage track volume points for same-position mix A/B and one-step adoption.

In the export dialog, **Separate tracks** delivers each strip after its inserts, fader and pan. **Buses and direct tracks** delivers the processed bus outputs and the tracks that feed the main mix directly. Stems share a start time and frame count. Master gain and limiting apply to the mixdown. The complete stems folder includes `stems.json` with timing and file names.

Shift-drag the timeline ruler or use **Select exact time range** in the transport to select an interval at millisecond resolution. Turn on **Loop preview** to listen repeatedly, press **Shift+M** to save the interval as a named range, or use **File → Export time selection…** to mix down the interval. **Escape** clears the temporary selection.

## Vox dubbing

In the multitrack workspace use **Vox dubbing…**. Choose a mode, track, exact time interval, optionally a single clip for replacement, and text/context. Open Vox from Wave, produce a candidate and explicitly return it. In Wave choose the pending task, check the return, listen, and apply. The operation creates project material and a new immutable assembly revision. Undo restores the previous arrangement.

Pending tasks are tied to a saved revision. If the arrangement changes, start a new request from the current version. The task directory is private to Wave and stable on the same Mac across reopens. File > Import Vox clip… reviews an independently exported Vox result and asks where to place it.

The launcher accepts `WAVE_VOX_BINARY` or `ECHO_VOX_BINARY` (absolute executable), then checks known local debug builds and the installed Vox app. The capability preflight and result format use the versioned Vox contract in ROADMAP.md.

Development integration runs with isolated fixture roots and the production Qt/Rust/CXX paths. See `scripts/test_vox_dubbing_ui.py` for a reproducible fixture-driven workflow.

Wave uses its own Infer Runtime consumer grant (`wave`) and protected credential store. The independent CLI can import a Wave-issued credential explicitly (`cargo run -p wave-cli -- import-infer-credential /protected/wave.token`). Vox dubbing runs in Vox with its own grant; no Wave credential is required for that workflow. The CPU editing and export paths remain available without inference.

## Native AI editing and recording

Use the title-bar AI button to open the conversation in the right sidebar. The inspector and the conversation share that column in both waveform and multitrack mode. The model picker reads the user's signed-in Codex or Gemini CLI. The AI stages validated native edit operations and offers local workflow actions; apply or dismiss a proposal in the review card. The conversation cannot access project file paths or audio. The source picker and selection determine the context; transcription text is optional. Use a new conversation to reset the active conversation context.

The composer shows the active model and reasoning level. Open the picker to adjust the supported reasoning levels, or open its model row to choose from the Codex and Gemini catalogs. The model list’s **Provider settings** button opens the optional CLI executable path for each service.

Wave's **AI audio repair** tool works on an original selection in the waveform editor or one exact pinned clip range in the multitrack editor. Select the clip and an interval inside it to use the same time range in repair and AI proposals. The tool prepares up to 60 seconds as canonical stereo 48 kHz WAV. While listening, switch between the original and candidates to compare at the same position. Keep the candidates or replace the timeline interval after review. Wave saves the media, processing receipt and arrangement update atomically and supports one undo/redo action for the arrangement. For separation, the vocals and accompaniment can share the same timeline location.

### Composable timeline proposals

Select a multitrack clip and optionally a temporary or named range within it. The conversation’s **Edit target** picker can switch to another clip that covers the same time range. In Wave’s AI conversation, or a new Codex session connected through **Edit → Connect external Codex**, describe the edit you want. A single `wave_stage_timeline_edit` proposal can combine `trim`, `denoise`, `gain`, `generate_sound`, and `place_sound`. The original clip remains the source. Trim keeps the specified interval in place. Denoise and gain affect that interval or the selected range. A generated effect can be saved in the project bin or placed at an exact time on a chosen track or a new track.

The conversation’s **Prepare audition** button opens the review. External MCP proposals prepare automatically in Wave and return a job receipt. Audition the affected audio and generated effect, then select **Apply proposal**. Wave records one arrangement revision for the batch, including immutable generation and processing evidence. One undo reverses the timeline changes.

For local denoise and gain proposals, **Project mix** compares the original and proposed edit through the existing tracks, inserts and buses. Denoise plays up to half a second of surrounding audio on each side so you can hear the joins. Up to 15 ms inside each edit edge blends back to the dry source. **Isolated clip** auditions the affected audio on its own. After a split, a range inside just one selected fragment can target that fragment directly. The conversation includes project Undo, Redo, Save and Open controls.

The external connection covers one Wave window at a time. **Edit → Disconnect external Codex** releases it. Denoising uses the local Wave capability and new sound effects use the configured OpenAI Sound subscription route.

The microphone action requests system permission on explicit start, supports a local input device, pause/resume and audition of a completed WAV candidate. Imports use the same independent-project material path.

The packaged tests use synthetic fixtures, including actual model Jobs, native audition and original byte identity checks. See scripts/test_wave_ai_ui.py.
