#!/usr/bin/env python3
"""Run real Wave native AI workflows on non-user synthetic fixtures.

The selected Codex/Gemini CLI must already be signed in. Infer Runtime
must authorize Wave for the chosen actual local operation. Never substitutes
a fake provider; no microphone access is requested by this script.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import sqlite3
import struct
import subprocess
import wave

DEFAULT_BINARY = Path(__file__).resolve().parents[2] / ".wave-local-build/current-debug/Wave.app/Contents/MacOS/Wave"
CASES = {
    "codex": ("codex", ""),
    "gemini": ("agy", ""),
    "provider-switch": ("codex", "provider-switch"),
    "restore-controls": ("codex", "restoration"),
    "multitrack": ("agy", "multitrack"),
    "clipboard": ("clipboard", ""),
    "narration": ("agy", "narration"),
    "sound": ("codex", "sound"),
    "music": ("codex", "music"),
    "sound-provider-switch": ("runtime", "sound-provider-switch"),
    "narration-provider-switch": ("runtime", "narration-provider-switch"),
}
RUNTIME_EDITS = ("denoise", "restore", "separate_vocals")
GENERATION_SWITCHES = ("sound-provider-switch", "narration-provider-switch")


def tone(path: Path, seconds: int, frequency: int) -> None:
    with wave.open(str(path), "wb") as output:
        output.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
        frames = bytearray()
        for index in range(24000 * seconds):
            frames.extend(struct.pack("<h", int(3000 * math.sin(2 * math.pi * frequency * index / 24000))))
        output.writeframes(frames)


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify_subscription_files(project: Path) -> dict:
    with sqlite3.connect(project.as_uri() + "?mode=ro", uri=True) as database:
        rows = database.execute("""
            SELECT a.path, g.receipt_json FROM generated_audio_receipts g
            JOIN assets a ON a.id = g.asset_id ORDER BY g.id
        """).fetchall()
        assert len(rows) == 2
        assert [json.loads(row[1])["runtime"]["job"]["placement"] for row in rows] == ["local", "cloud"]
        audio, encoded_receipt = rows[1]
        pair = json.loads(encoded_receipt)["subscription"]
        continuation = Path(audio).with_name(pair["continuation_hash"] + ".dat").as_posix()
        for path, digest_key in [(audio, "wav_sha256"), (continuation, "continuation_sha256")]:
            chunks = database.execute("SELECT data FROM editor_project_chunks WHERE path = ? ORDER BY ordinal", (path,)).fetchall()
            assert chunks
            payload = b"".join(chunk[0] for chunk in chunks)
            assert hashlib.sha256(payload).hexdigest() == pair[digest_key]
            if path == continuation:
                assert len(payload) == pair["continuation_bytes"]
        return {"frames": pair["frames"], "sample_rate_hz": pair["sample_rate_hz"], "channels": pair["channels"],
                "paired_hashes_verified": True}


def exercise(args, name: str) -> dict:
    root = args.root / name
    root.mkdir(exist_ok=False)
    inputs = []
    environment = {key: val for key, val in os.environ.items() if not key.startswith(("ECHO_DEBUG_", "WAVE_DEBUG_"))}
    environment.update(
        QT_QPA_PLATFORM=args.platform,
        WAVE_DEBUG_TEST_PROFILE="1",
        ECHO_DEBUG_INDEPENDENT_ROOT=str(root),
        ECHO_DEBUG_EDITOR_SESSION_HOME=str(root / "editor-sessions"),
    )
    runtime_edit = name in RUNTIME_EDITS
    if runtime_edit:
        environment["WAVE_DEBUG_AUDIO_EDIT_KIND"] = name
        if not args.speech:
            raise ValueError("pass a synthetic speech WAV at least five seconds long for actual model repair")
        source = root / "speech.wav"
        shutil.copy2(args.speech, source)
        inputs.append(source)
        if name != "denoise":
            extra = root / "other.wav"
            tone(extra, 3, 570)
            inputs.append(extra)
    else:
        provider, case = CASES[name]
        environment["WAVE_DEBUG_ASSISTANT_PROVIDER"] = provider
        environment["WAVE_DEBUG_ASSISTANT_CASE"] = case
        if provider == "codex":
            environment["WAVE_DEBUG_ASSISTANT_MODEL"] = args.codex_model
            environment["WAVE_DEBUG_ASSISTANT_EFFORT"] = args.codex_effort
        if provider == "agy" and args.gemini_model:
            environment["WAVE_DEBUG_ASSISTANT_MODEL"] = args.gemini_model
        if case not in ("sound", "music", "narration", *GENERATION_SWITCHES):
            source = root / "source.wav"
            tone(source, 8, 310)
            inputs.append(source)
        if name in ("multitrack", "clipboard"):
            extra = root / "other.wav"
            tone(extra, 3, 570)
            inputs.append(extra)
    before = {path: digest(path) for path in inputs}
    project = root / ("processed.wave" if runtime_edit else "assistant.wave")

    def run(reopen):
        mode = "reopen" if reopen else "result"
        report = root / f"{mode}.json"
        environment["ECHO_DEBUG_INDEPENDENT_REPORT"] = str(report)
        if reopen:
            environment["ECHO_DEBUG_INDEPENDENT_REOPEN"] = "1"
        arguments = ["--project", str(project)] if reopen else ["--edit", *map(str, inputs)]
        with (root / f"{mode}.log").open("wb") as log:
            status = subprocess.run([str(args.binary), *arguments], env=environment,
                                    stdout=log, stderr=subprocess.STDOUT, timeout=420).returncode
        result = json.loads(report.read_text())
        if status or not result.get("ok"):
            raise RuntimeError(f"{name} {mode}: {result.get('error') or 'native validation failed'}; see {report}")
        return result

    result = run(False)
    reopened = run(True)
    if any(digest(path) != value for path, value in before.items()):
        raise RuntimeError(f"{name}: original source bytes changed")
    evidence = {"case": name, "ok": True, "process": result, "reopen": reopened}
    if name in GENERATION_SWITCHES:
        evidence["packed_subscription"] = verify_subscription_files(project)
    return evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("cases", nargs="+", choices=(*CASES, *RUNTIME_EDITS))
    parser.add_argument("--binary", type=Path, default=DEFAULT_BINARY)
    parser.add_argument("--speech", type=Path)
    parser.add_argument("--platform", choices=("offscreen", "cocoa"), default="offscreen")
    parser.add_argument("--codex-model", default="gpt-6.2-sol")
    parser.add_argument("--codex-effort", default="max")
    parser.add_argument("--gemini-model", default="")
    args = parser.parse_args()
    args.root = args.root.resolve()
    args.binary = args.binary.resolve()
    if args.speech:
        args.speech = args.speech.resolve()
    args.root.mkdir(parents=True, exist_ok=True)
    results = []
    for name in args.cases:
        result = exercise(args, name)
        results.append(result)
        print(f"{name}: passed", flush=True)
    (args.root / "results.json").write_text(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
