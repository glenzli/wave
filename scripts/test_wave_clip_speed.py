#!/usr/bin/env python3
"""Exercise local Wave clip speed with synthetic tones and real audio playback."""

import argparse
import json
import math
import os
import struct
import subprocess
import wave
from pathlib import Path


DEFAULT_APP = Path(__file__).resolve().parents[2] / ".wave-local-build/current-debug/Wave.app/Contents/MacOS/Wave"
SAMPLE_RATE = 48_000


def tone(path, frequency, duration):
    with wave.open(str(path), "wb") as sink:
        sink.setparams((1, 2, SAMPLE_RATE, 0, "NONE", "not compressed"))
        sink.writeframes(b"".join(
            struct.pack("<h", round(8000 * math.sin(2.0 * math.pi * frequency * i / SAMPLE_RATE)))
            for i in range(SAMPLE_RATE * duration)
        ))


def run(app, root, mode, phase, files, platform):
    report = root / f"{phase}.json"
    env = {k: v for k, v in os.environ.items() if not k.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_"))}
    env.update(QT_QPA_PLATFORM=platform, WAVE_DEBUG_TEST_PROFILE="1",
               WAVE_DEBUG_ASSISTANT_CASE=f"clip-speed-{mode}-{phase}",
               ECHO_DEBUG_INDEPENDENT_ROOT=str(root), ECHO_DEBUG_INDEPENDENT_REPORT=str(report))
    with (root / f"{phase}.log").open("wb") as log:
        status = subprocess.run([str(app), *map(str, files)], env=env,
                                stdout=log, stderr=subprocess.STDOUT, timeout=90)
    if not report.is_file():
        raise RuntimeError(f"{phase} returned {status.returncode} without a report")
    result = json.loads(report.read_text())
    if status.returncode or not result.get("ok"):
        raise RuntimeError(f"{phase}: {result}")
    return result["facts"]


def read_mix(path):
    with wave.open(str(path), "rb") as source:
        assert (source.getframerate(), source.getnchannels(), source.getsampwidth()) == (48_000, 2, 3)
        assert source.getnframes() == 5600 * 48, "speed moved the later track"
        return source.readframes(source.getnframes())


def frequency_of_clip(mix):
    first, end = 1200 * 48, 2200 * 48
    levels = [int.from_bytes(mix[frame * 6:frame * 6 + 3], "little", signed=True)
              for frame in range(first, end)]
    assert max(map(abs, levels)) > 100_000
    crossings = [index for index, (left, right) in enumerate(zip(levels, levels[1:]))
                 if left <= 0 < right]
    return (len(crossings) - 1) * SAMPLE_RATE / (crossings[-1] - crossings[0])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    parser.add_argument("--platform", choices=("offscreen", "cocoa"), default="offscreen")
    args = parser.parse_args()
    app = args.app.resolve()
    root = args.root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    original = root / "01 Synthetic 440 Hz.wav"
    later = root / "02 Later reference.wav"
    tone(original, 440, 4)
    tone(later, 660, 1)
    results = []
    for mode in ("fast", "slow"):
        work = root / mode
        work.mkdir(exist_ok=True)
        applied = run(app, work, mode, "apply", ["--edit", original, later], args.platform)
        reopened = run(app, work, mode, "reopen", ["--project", work / "Clip speed.wave"], args.platform)
        assert applied["assetId"] == reopened["assetId"]
        assert applied["singleUndoRedo"] and reopened["reopened"]
        assert applied["clipDurationMillis"] == (2400 if mode == "fast" else 4000)
        mix = read_mix(work / "Adopted mix.wav")
        assert mix == read_mix(work / "Reopened mix.wav"), "reopen changed the exported audio"
        pitch = frequency_of_clip(mix)
        assert abs(pitch - 440) < 0.5, f"unexpected pitch {pitch:.3f} Hz"
        results.append({"mode": mode, **applied, "pitchHz": pitch, "reopenedMixPcmEqual": True})
        print(f"{mode}: {applied['clipDurationMillis']} ms, {pitch:.3f} Hz, saved mix PCM identical", flush=True)
    (root / "verification.json").write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
