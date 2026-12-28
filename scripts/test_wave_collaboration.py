#!/usr/bin/env python3
"""Run packaged Wave collaboration phases with isolated synthetic material.

Prepare creates real Wave requests. Export their takes from the corresponding
Rhythm or Vox app, then run the relevant adoption and reopened export phases.
"""
import argparse
from array import array
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import wave

RATE = 48_000
DEFAULT_BINARY = (
    Path(__file__).resolve().parents[2] / ".wave-local-build/current-debug/Wave.app/Contents/MacOS/Wave"
)
PHASES = ("prepare", "rhythm", "rhythm-update", "rhythm-edited-update", "rhythm-standalone",
          "rhythm-status", "rhythm-mixer", "rhythm-transfer", "rhythm-transfer-cancel", "rhythm-transfer-portable",
          "rhythm-transfer-roundtrip", "voice-overlay", "voice-replace", "assistant", "long-reference", "long-voice")


def inputs(root):
    sources = []
    for name, hz in (("Interview anchor", 300), ("Interview room", 640)):
        path = root / f"{name}.wav"
        if not path.exists():
            cycle = array("h", (round(2400 * math.sin(math.tau * hz * frame / RATE))
                                for frame in range(RATE // 20)))
            with wave.open(str(path), "wb") as output:
                output.setparams((1, 2, RATE, 0, "NONE", ""))
                output.writeframes((cycle * (22 * 20)).tobytes())
        sources.append(path)
    return sources


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(args, phase, files):
    root = args.root
    report = root / f"{phase}.json"
    report.unlink(missing_ok=True)
    for stage in (3, 6):
        report.with_suffix(f".json.{stage}.png").unlink(missing_ok=True)
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_")) and not key.endswith("_API_KEY")}
    env.update(
        ECHO_DEBUG_INDEPENDENT_ROOT=str(root),
        ECHO_DEBUG_INDEPENDENT_REPORT=str(report),
        WAVE_DEBUG_TEST_PROFILE=str(root / "profile"),
        WAVE_DEBUG_ASSISTANT_CASE=f"collaboration-{phase}",
        QT_QPA_PLATFORM=args.platform,
        WAVE_RHYTHM_BINARY=str(args.rhythm.resolve() if args.rhythm else root / "manual-rhythm-launch"),
        VOX_WORKBENCH_DATA_DIR=str(root / "vox-workbench"),
    )
    if phase == "assistant":
        binary = shutil.which("codex")
        if not binary:
            raise RuntimeError("Codex is required to test the live Wave assistant")
        status = subprocess.run([binary, "login", "status"], env=env, capture_output=True,
                                text=True, timeout=15)
        if "using ChatGPT" not in status.stdout + status.stderr:
            raise RuntimeError("The live test needs an existing ChatGPT sign-in")
        env.update(WAVE_DEBUG_ASSISTANT_PROVIDER="codex", WAVE_CODEX_BINARY=binary)
    if phase == "rhythm-standalone" or phase.startswith("rhythm-transfer"):
        env["WAVE_DEBUG_DIALOGUE_FIXTURE"] = json.dumps({"rhythmManifest": str(args.manifest.resolve()),
                                                        "rhythmStart": args.start_ms})
    log = report.with_suffix(".log")
    with log.open("wb") as output:
        process = subprocess.run([str(args.binary.resolve()), *map(str, files)], env=env,
                                 stdout=output, stderr=subprocess.STDOUT, timeout=150)
    result = json.loads(report.read_text()) if report.exists() else {}
    if process.returncode or not result.get("ok"):
        raise RuntimeError(f"{phase}: {result}; see {log}")
    return result


def guide_file(request_path, field):
    if field == "audio_file":
        raw = json.loads((request_path.parent / "reference.json").read_text())
    else:
        raw = json.loads(request_path.read_text())["reference"]
    return request_path.parent / raw[field], raw


def guide_geometry(path, frames):
    with wave.open(str(path), "rb") as source:
        assert (source.getframerate(), source.getnchannels(), source.getsampwidth(),
                source.getnframes()) == (RATE, 2, 2, frames)


def pcm(path):
    with wave.open(str(path), "rb") as source:
        parameters = (source.getframerate(), source.getnchannels(),
                      source.getsampwidth(), source.getnframes())
        return parameters, source.readframes(source.getnframes())


def compare(args, mode):
    baseline = f"{mode}-baseline.wav" if mode in ("rhythm-mixer", "rhythm-edited-update") else "original.wav"
    before_params, before = pcm(args.root / baseline)
    after_params, after = pcm(args.root / f"{mode}.wav")
    assert before_params == after_params, (before_params, after_params)
    rate, channels, width, frames = before_params
    if mode in ("rhythm", "rhythm-update", "rhythm-mixer"):
        start, end = 2000, 18000
    elif mode == "rhythm-edited-update":
        start, end = 2000, 18500
    elif mode == "rhythm-standalone":
        start = 1000
        end = start + json.loads(args.manifest.read_text())["frames"] // 48
    elif mode == "voice-replace":
        start, end = 1000, 3500
    else:
        prepared = json.loads((args.root / "prepare-verified.json").read_text())
        manifest = Path(prepared["overlay_request"]).with_name("result.json")
        start, end = 0, json.loads(manifest.read_text())["duration_ms"]
    first, last = (time * rate // 1000 * channels * width for time in (start, end))
    assert before[:first] == after[:first] and before[last:] == after[last:], "non-target PCM changed"
    assert before[first:last] != after[first:last], "adopted audio did not affect the mix"
    if mode == "rhythm-update":
        _, previous = pcm(args.root / "rhythm.wav")
        assert previous[first:last] != after[first:last], "the new score version did not change the cue"
    return {"outside_range_pcm_identical": True, "range_ms": [start, end],
            "unchanged_frames_outside_range": frames - (last - first) // (channels * width),
            "delivered_audio_sha256": hashlib.sha256(after).hexdigest()}


def compare_long_cue(original, adopted, bounds):
    with wave.open(str(original), "rb") as before, wave.open(str(adopted), "rb") as after:
        assert before.getparams() == after.getparams(), "the full mix geometry changed"
        frames = before.getnframes()
        rate = before.getframerate()
        start, end = (millis * rate // 1000 for millis in bounds)
        assert 0 < start < end < frames
        size = before.getsampwidth() * before.getnchannels()
        changed_inside = False
        cursor = 0
        for limit, inside in ((start, False), (end, True), (frames, False)):
            while cursor < limit:
                count = min(limit - cursor, 1 << 17)
                original_pcm = before.readframes(count)
                adopted_pcm = after.readframes(count)
                assert len(original_pcm) == len(adopted_pcm) == count * size, cursor
                if inside:
                    changed_inside |= original_pcm != adopted_pcm
                else:
                    assert original_pcm == adopted_pcm, f"PCM changed outside the cue near frame {cursor}"
                cursor += count
    assert changed_inside, "the adopted music did not change the cue mix"
    return {"sample_rate": rate, "total_frames": frames, "outside_range_pcm_identical": True,
            "unchanged_frames_before": start, "unchanged_frames_after": frames - end}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("phase", choices=PHASES)
    parser.add_argument("--binary", type=Path, default=DEFAULT_BINARY)
    parser.add_argument("--rhythm", type=Path)
    parser.add_argument("--manifest", type=Path, help="Rhythm stem manifest for the standalone import check")
    parser.add_argument("--project", type=Path, help="Isolated portable project for checks that consume a saved project")
    parser.add_argument("--start-ms", type=int, help="Place the benchmark Rhythm cue at this point in the project")
    parser.add_argument("--voice-fixture", type=Path, help="Existing synthetic Vox result for the long-project consumer check")
    parser.add_argument("--platform", default="cocoa")
    args = parser.parse_args()
    if (args.phase == "rhythm-standalone" or args.phase.startswith("rhythm-transfer")) and not args.manifest:
        parser.error("--manifest is required for the Rhythm import check")
    if (args.phase == "long-reference" or args.phase.startswith("rhythm-transfer")) and not args.project:
        parser.error("--project is required for this check")
    if args.phase == "long-voice" and not args.voice_fixture:
        parser.error("--voice-fixture is required for the long voice check")
    args.root = args.root.resolve()
    args.root.mkdir(parents=True, exist_ok=True)
    originals = [] if args.phase.startswith("rhythm-transfer") else inputs(args.root)
    frozen = {path: sha256(path) for path in originals}
    if args.phase == "prepare":
        result = run(args, args.phase, ["--edit", *originals])
        rhythm = Path(result["rhythm_guide"]).with_name("request.json")
        result["rhythm_request"] = str(rhythm)
        audio, reference = guide_file(rhythm, "file")
        guide_geometry(audio, 16 * RATE)
        assert sha256(audio) == reference["sha256"]
        for key, seconds in (("overlay_request", 22), ("replace_request", 2.5)):
            audio, reference = guide_file(Path(result[key]), "audio_file")
            guide_geometry(audio, int(seconds * RATE))
            assert reference["frames"] == int(seconds * RATE)
    elif args.phase in ("assistant", "rhythm-status") or args.phase.startswith("rhythm-transfer"):
        default = "rhythm-update.wave" if args.phase == "rhythm-status" else "original.wave"
        result = run(args, args.phase, ["--project", args.project or args.root / default])
        if args.phase == "rhythm-transfer-portable":
            project = args.root / "rhythm-transfer-portable.wave"
            for edge in ("head", "tail"):
                label = f"long-{edge}-transfer"
                result[f"reopened_{edge}"] = run(args, f"export-{label}", ["--project", project])
        if args.phase == "rhythm-transfer-roundtrip":
            project = args.root / "rhythm-transfer-roundtrip.wave"
            assert result["switches_kept_position"] and result["undo_redo"]
            original = run(args, "export-interview-original", ["--project", args.project])
            reopened = run(args, "export-interview-adopted", ["--project", project])
            assert reopened["track_count"] == result["track_count"] == original["track_count"] + 8
            result["pcm"] = compare_long_cue(args.root / "interview-original.wav",
                                             args.root / "interview-adopted.wav", result["review_range"])
            result["reopened"] = reopened
    elif args.phase == "long-reference":
        result = run(args, args.phase, ["--project", args.project.resolve()])
        task = Path(result["request"]).parent
        assert not (task / "reference.json").exists() and not (task / "reference.wav").exists()
    elif args.phase == "long-voice":
        request = json.loads((args.root / "long-reference-verified.json").read_text())
        request_path = Path(request["request"])
        result_fixture = args.voice_fixture.resolve()
        manifest = json.loads(result_fixture.read_text())
        manifest["request_id"] = json.loads(request_path.read_text())["request_id"]
        manifest["request_blake3"] = request["request_hash"]
        # Reuse the previous synthetic take as a consumer-side fixture for this
        # new isolated request. The voice WAV and its provenance stay identical.
        shutil.copyfile(result_fixture.with_name("voice.wav"), request_path.with_name("voice.wav"))
        request_path.with_name("result.json").write_text(json.dumps(manifest))
        result = run(args, args.phase, ["--project", args.root / "long-original.wave"])
        for version in ("original", "voice"):
            for edge in ("head", "tail"):
                name = f"long-{edge}-{version}"
                run(args, f"export-{name}", ["--project", args.root / f"long-{version}.wave"])
        assert pcm(args.root / "long-head-original.wav") != pcm(args.root / "long-head-voice.wav")
        assert pcm(args.root / "long-tail-original.wav") == pcm(args.root / "long-tail-voice.wav")
        result["reopened_tail_pcm_identical"] = True
    else:
        original = "rhythm.wave" if args.phase in ("rhythm-update", "rhythm-edited-update") else "original.wave"
        result = run(args, args.phase, ["--project", args.project or args.root / original])
        result["reopened"] = run(args, "export-" + args.phase,
                                 ["--project", args.root / f"{args.phase}.wave"])
        result.update(compare(args, args.phase))
    assert frozen == {path: sha256(path) for path in originals}, "an Original WAV changed"
    output = args.root / f"{args.phase}-verified.json"
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(output)
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
