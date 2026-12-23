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

## Vox dubbing

In the multitrack workspace use **Vox dubbing…**. Choose a mode, track, exact time interval, optionally a single clip for replacement, and text/context. Open Vox from Wave, produce a candidate and explicitly return it. In Wave choose the pending task, check the return, listen, and apply. The operation creates project material and a new immutable assembly revision. Undo restores the previous arrangement.

Pending tasks are tied to a saved revision. If the arrangement changes, start a new request from the current version. The task directory is private to Wave and stable on the same Mac across reopens. File > Import Vox clip… reviews an independently exported Vox result and asks where to place it.

The launcher accepts `WAVE_VOX_BINARY` or `ECHO_VOX_BINARY` (absolute executable), then checks known local debug builds and the installed Vox app. The capability preflight and result format use the versioned Vox contract in ROADMAP.md.

Development integration runs with isolated fixture roots and the production Qt/Rust/CXX paths. See `scripts/test_vox_dubbing_ui.py` for a reproducible fixture-driven workflow.

Wave uses its own Infer Runtime consumer grant (`wave`) and protected credential store. The independent CLI can import a Wave-issued credential explicitly (`cargo run -p wave-cli -- import-infer-credential /protected/wave.token`). Vox dubbing runs in Vox with its own grant; no Wave credential is required for that workflow. The CPU editing and export paths remain available without inference.
