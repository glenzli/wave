#!/usr/bin/env python3
"""Exercise a 45-minute interview in the packaged Wave editor with isolated sources."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import resource
import sqlite3
import subprocess
import sys
import time


DEFAULT_APP = Path(__file__).resolve().parents[2] / ".wave-local-build/current-debug/Wave.app/Contents/MacOS/Wave"


def sha256(path):
    with path.open("rb") as audio:
        return hashlib.file_digest(audio, "sha256").hexdigest()


def latest_document(path):
    with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=0.15) as db:
        row = db.execute("SELECT document_json FROM sound_assembly_revisions ORDER BY id DESC LIMIT 1").fetchone()
    return json.loads(row[0]) if row else None


def environment(root, phase):
    env = {key: value for key, value in os.environ.items() if not key.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_"))}
    env.update(QT_QPA_PLATFORM="offscreen", WAVE_DEBUG_TEST_PROFILE="1",
               WAVE_DEBUG_ASSISTANT_CASE="interview-" + phase,
               WAVE_DEBUG_INTERVIEW_START_MILLIS=str(round(1000 * time.time())),
               ECHO_DEBUG_INDEPENDENT_ROOT=str(root),
               ECHO_DEBUG_INDEPENDENT_REPORT=str(root / (phase + ".json")))
    return env


def run(app, root, phase, arguments):
    started = time.perf_counter()
    with (root / (phase + ".log")).open("wb") as log:
        status = subprocess.run([str(app), *map(str, arguments)], env=environment(root, phase),
                                stdout=log, stderr=subprocess.STDOUT, timeout=1800)
    elapsed = time.perf_counter() - started
    report = root / (phase + ".json")
    if not report.is_file():
        raise RuntimeError(f"{phase} returned {status.returncode} without a report")
    result = json.loads(report.read_text())
    if status.returncode or not result.get("ok"):
        raise RuntimeError(f"{phase}: {result}")
    peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    if sys.platform != "darwin":
        peak *= 1024
    result["processWallMillis"] = round(1000 * elapsed)
    result["peakChildRssMiB"] = round(peak / 1024 ** 2, 1)
    report.write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
    return result


def checkpoint_crash(app, root, project):
    home = root / ".editor-sessions"
    existing = set(home.glob("*/catalog.sqlite"))
    source_hash = sha256(project)
    with (root / "crash.log").open("wb") as log:
        child = subprocess.Popen([str(app), "--project", str(project)], env=environment(root, "crash"),
                                 stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 120
            while time.monotonic() < deadline and child.poll() is None:
                for catalog in set(home.glob("*/catalog.sqlite")) - existing:
                    try:
                        doc = latest_document(catalog)
                    except sqlite3.Error:
                        continue
                    if not doc or doc["buses"][0]["gainCentibels"] != -425:
                        continue
                    marker = next((item for item in doc["markers"] if item["name"].startswith("Recovery checkpoint ")), None)
                    if marker is None:
                        continue
                    checkpoint_delay = round(time.time() * 1000) - int(marker["name"].split()[-1])
                    child.kill()
                    assert child.wait(timeout=20) == -9
                    assert sha256(project) == source_hash, "unsaved editing changed the portable file"
                    evidence = {"workspace": str(catalog.parent), "checkpointMillis": checkpoint_delay,
                                "processExit": -9, "portableHashPreserved": True, "recoveredMarker": marker}
                    (root / "crash-evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
                    return evidence
                time.sleep(0.08)
            raise RuntimeError(f"no autosaved checkpoint was observed in the fixture (exit {child.poll()})")
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=20)


def stream_geometry(path):
    result = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries",
        "stream=codec_name,sample_rate,channels,time_base,duration_ts,bits_per_raw_sample",
        "-of", "json", str(path)
    ])
    stream, = json.loads(result)["streams"]
    assert stream["codec_name"] == "flac" and stream["bits_per_raw_sample"] == "24"
    assert stream["sample_rate"] == "48000" and stream["channels"] == 2
    assert stream["time_base"] == "1/48000" and stream["duration_ts"] == 129_600_000
    return stream["duration_ts"]


def pcm_digest(path):
    return subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0",
                                    "-c:a", "pcm_s24le", "-f", "hash", "-hash", "sha256", "-"]).decode().strip()


def verify(root):
    delivery = json.loads((root / "deliver.json").read_text())["facts"]
    master = root / "Interview master.flac"
    offset = stream_geometry(master)
    counts = []
    for key, expected in (("busStemsPath", 3), ("trackStemsPath", 12)):
        directory = Path(delivery[key])
        manifest = json.loads((directory / "stems.json").read_text())
        assert (manifest["startMillis"], manifest["frames"], manifest["sampleRate"]) == (0, offset, 48000)
        assert len(manifest["files"]) == expected
        assert all(stream_geometry(directory / item["file"]) == offset for item in manifest["files"])
        counts.append(expected)
    reopened = root / "Interview reopened master.flac"
    assert stream_geometry(reopened) == offset
    master_digest = pcm_digest(master)
    assert master_digest == pcm_digest(reopened), "the reopened project changed the mastered audio"
    evidence = {"fullLengthFrames": offset, "busStems": counts[0], "trackStems": counts[1],
                "masterSampleEqualAfterReopen": True, "masterPcmSha256": master_digest.removeprefix("SHA256=")}
    (root / "delivery-verification.json").write_text(json.dumps(evidence, indent=2) + "\n")
    return evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=("prepare", "deliver", "transport", "reopen", "crash", "resume", "verify"))
    parser.add_argument("root", type=Path)
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    parser.add_argument("--sources", type=Path)
    parser.add_argument("--project", type=Path)
    parser.add_argument("--reference-master", type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    app = args.app.resolve()

    if args.phase == "prepare":
        sources = sorted(args.sources.resolve().glob("*.wav")) if args.sources else []
        if len(sources) != 12:
            parser.error("prepare requires --sources with twelve named interview WAV fixtures")
        result = run(app, root, "prepare", ["--edit", *sources])
    elif args.phase == "deliver":
        for name in ("bus-delivery", "track-delivery"):
            (root / name).mkdir(exist_ok=True)
        result = run(app, root, "deliver", ["--project", (args.project or root / "Interview AI edit.wave").resolve()])
    elif args.phase == "transport":
        result = run(app, root, "transport", ["--project", (args.project or root / "Interview delivery.wave").resolve()])
    elif args.phase == "reopen":
        result = run(app, root, "reopen", ["--project", (args.project or root / "Interview delivery.wave").resolve()])
        if args.reference_master:
            rendered = root / "Interview reopened master.flac"
            assert stream_geometry(rendered) == stream_geometry(args.reference_master)
            digest = pcm_digest(rendered)
            assert digest == pcm_digest(args.reference_master), "optimized render changed the interview PCM"
            result["masterPcmSha256"] = digest.removeprefix("SHA256=")
            result["matchesReferenceMaster"] = True
            (root / "reopen.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
    elif args.phase == "crash":
        result = checkpoint_crash(app, root, root / "Interview delivery.wave")
    elif args.phase == "resume":
        evidence = json.loads((root / "crash-evidence.json").read_text())
        result = run(app, root, "resume", ["--resume-editor", evidence["workspace"]])
    else:
        result = verify(root)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
