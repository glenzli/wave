#!/usr/bin/env python3
"""Drive the packaged Wave chat with an isolated, non-musical scene fixture."""
import argparse
from array import array
import hashlib
import json
import math
import os
from pathlib import Path
import random
import shlex
import shutil
import subprocess
import sys
import wave

RATE = 48000
LENGTH = 16
PROJECT = Path(__file__).resolve().parents[1]
NAMES = ("01 Voice", "02 Hall", "03 Room", "04 Foley")
PROMPT = (
    "这是原创新合成的短场景。对白人物起初隔墙，5.15 秒有开门声，约 7.05 秒走进房间。"
    "Dialogue 是干对白，Hall ambience 是走廊底声，Room tone 是房间底声。"
    "请从当前选区和真实片段 ID 自己决定开始、过渡和结束点，"
    "一起处理对白远近、隔墙遮挡、两边底声交接和小房间混响。"
    "门口保持连贯，不做夸张回声。用 wave_stage_scene_transition 提一条可整混 A/B 的方案。"
    "Unrelated foley 是定位参考，保留它的声音和位置。简述为什么选这些参数。"
)


def checksum(data):
    return hashlib.sha256(data).hexdigest()


def fixtures(root):
    folder = root / "inputs"
    folder.mkdir(exist_ok=True)
    paths = [folder / (name + ".wav") for name in NAMES]
    if all(path.is_file() for path in paths):
        return paths
    voice = array("h", [0]) * (LENGTH * RATE)
    lines = (
        (1.48, "Can you hear me from over here?"),
        (4.38, "I'm opening the door now. Keep talking, I'm almost there."),
        (8.87, "There you are. I'll put the recorder on the table."),
    )
    for index, (start, text) in enumerate(lines):
        scratch = folder / f"spoken-{index}.aiff"
        subprocess.run(["/usr/bin/say", "-v", "Samantha", "-r", "172", "-o", scratch, text],
                       check=True, timeout=30)
        samples = array("h", subprocess.check_output([
            "ffmpeg", "-v", "error", "-nostdin", "-i", scratch, "-ac", "1", "-ar", str(RATE),
            "-f", "s16le", "-",
        ]))
        scratch.unlink()
        peak = max(abs(sample) for sample in samples)
        assert peak > 0
        offset = round(start * RATE)
        for i, sample in enumerate(samples):
            fade = min(1, i / 480, (len(samples) - 1 - i) / 480)
            if offset + i < len(voice):
                voice[offset + i] = round(sample * 14700 / peak * fade)

    rng = random.Random(613)
    hall, room, foley = array("h"), array("h"), array("h")
    hall_noise = room_noise = 0.0
    hits = (4.69, 5.15, 5.76, 6.47, 7.05, 13.22)
    for i in range(LENGTH * RATE):
        time = i / RATE
        white = rng.uniform(-1, 1)
        hall_noise = .97 * hall_noise + .03 * white
        room_noise = .87 * room_noise + .13 * white
        hall.append(round(2100 * hall_noise + 44 * math.sin(time * 337)))
        room.append(round(560 * room_noise + 23 * math.sin(time * 625)))
        transient = sum(math.exp(-44 * (time - at)) for at in hits if at <= time < at + .14)
        foley.append(round(4200 * white * transient))
    for path, samples in zip(paths, (voice, hall, room, foley), strict=True):
        with wave.open(str(path), "wb") as output:
            output.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            output.writeframes(samples.tobytes())
    return paths


def fixture_provider(root):
    # This replay exercises the same staged tool and UI locally. Its evidence
    # is kept separate from the logged-in model run.
    body = (PROJECT / "scripts/tests/wave_test_codex.py").read_text()
    marker = '            if "Use External Air" in prompt or "Replace Room Bed" in prompt:'
    scene = '''            if "Unrelated foley" in prompt:
                tool(101, thread, turn, "wave_stage_scene_transition", {
                    "dialogue_clip_id": tracks["Dialogue"]["clips"][0]["id"],
                    "room_tone_clip_id": tracks["Room tone"]["clips"][0]["id"],
                    "hall_tone": {"clip_id": tracks["Hall ambience"]["clips"][0]["id"], "gain_centibels": -1300},
                    "start_ms": 1100, "opening_ms": 5150, "arrival_ms": 7050, "end_ms": 12150,
                    "far_gain_centibels": -1000, "wall_percent": 86, "room_tone_gain_centibels": 800,
                    "room_return_centibels": -1600, "room_decay_ms": 1200,
                    "reason": "Fixed test plan crossing the synthetic door cue."
                })
                operations = []
                reply = "Fixed local test plan staged."
            elif "Use External Air" in prompt or "Replace Room Bed" in prompt:'''
    assert body.count(marker) == 1
    path = root / "fixture-codex"
    path.write_text(body.replace(marker, scene))
    path.chmod(0o700)
    return path


def launch(args, root, phase, arguments, provider, model):
    directory = root / phase
    directory.mkdir(exist_ok=True)
    for name in ("original", "candidate", "undone", "reopened"):
        (directory / name).mkdir(exist_ok=True)
    output = directory / "report.json"
    home = directory / "profile"
    home.mkdir()
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_")) and not key.endswith("_API_KEY")}
    env.update(QT_QPA_PLATFORM="cocoa", WAVE_DEBUG_TEST_PROFILE="1",
               WAVE_DEBUG_ASSISTANT_CASE="scene-" + phase, ECHO_DEBUG_INDEPENDENT_ROOT=str(directory),
               ECHO_DEBUG_INDEPENDENT_REPORT=str(output), TMPDIR=str(args.root / "temporary"),
               CFFIXED_USER_HOME=str(home),
               WAVE_CODEX_BINARY="/usr/bin/false")
    if phase == "review":
        env.update(WAVE_DEBUG_ASSISTANT_PROVIDER="codex", WAVE_DEBUG_ASSISTANT_MODEL=model,
                   WAVE_DEBUG_ASSISTANT_EFFORT=args.effort,
                   WAVE_DEBUG_DIALOGUE_FIXTURE=json.dumps({"prompt": PROMPT}),
                   WAVE_CODEX_BINARY=str(provider))
    with (directory / "app.log").open("wb") as log:
        process = subprocess.run([str(args.app), *map(str, arguments)], env=env,
                                 stdout=log, stderr=subprocess.STDOUT, timeout=350)
    result = json.loads(output.read_text()) if output.is_file() else {}
    if process.returncode or not result.get("ok"):
        raise RuntimeError(f"{phase} stage {result.get('stage')}: {result.get('error')}")
    print(phase, "passed", flush=True)
    return result["facts"]


def read_pcm(package, kind, name=None):
    folder = Path(package)
    info = json.loads((folder / "delivery.json").read_text())
    entry, = [file for file in info["files"] if file["type"] == kind and (name is None or file["name"] == name)]
    with wave.open(str(folder / entry["file"]), "rb") as source:
        assert source.getframerate() == RATE and source.getnchannels() == 2
        assert source.getsampwidth() == 3 and source.getnframes() == LENGTH * RATE
        return source.readframes(source.getnframes())


def verify(prepared, reviewed, reopened):
    init = prepared["package"]
    final = reopened["package"]
    plan = reviewed["plan"]
    baseline = read_pcm(init, "master")
    candidate = read_pcm(reviewed["candidatePackage"], "master")
    actual = read_pcm(final, "master")
    start = plan["start_ms"] * 48
    end = plan["end_ms"] * 48
    assert candidate == actual, "The reopened scene sounds different from the audition candidate"
    assert baseline == read_pcm(reviewed["undoPackage"], "master"), "One Undo changed the original mix"
    foley = read_pcm(init, "track", "Unrelated foley")
    for after in (reviewed["candidatePackage"], final, reviewed["undoPackage"]):
        assert foley == read_pcm(after, "track", "Unrelated foley")
    for name in ("Dialogue", "Hall ambience", "Room tone"):
        original = read_pcm(init, "track", name)
        adopted = read_pcm(final, "track", name)
        assert original[:start * 6] == adopted[:start * 6], f"{name} changed before the scene"
        assert original[end * 6:] == adopted[end * 6:], f"{name} changed after the scene"
    assert baseline[:start * 6] == actual[:start * 6], "Audio changed before the scene"
    first, tail_start, last = None, None, None
    for frame in range(start, LENGTH * RATE):
        offset = frame * 6
        if baseline[offset:offset + 6] != actual[offset:offset + 6]:
            if first is None:
                first = frame
            if frame >= end and tail_start is None:
                tail_start = frame
            last = frame
    assert first is not None and tail_start is not None, "No room tail after scene input ends"
    assert last < LENGTH * RATE - 4800, "The room tail reached the end of the fixture"
    outside = reviewed["impact"]["outside"]
    assert outside and outside[0]["start_frame"] == tail_start and outside[-1]["end_frame"] == last + 1, (
        "The room tail shown in review differs from the reopened master"
    )
    assert reviewed["continuity"]["missing_frames"] == reviewed["continuity"]["max_frame_delta"] == 0
    assert reviewed["exchangeId"] == reopened["reopenedExchangeId"]
    return {
        "audition_candidate_pcm_sha256": checksum(candidate),
        "saved_reopened_pcm_sha256": checksum(actual),
        "undo_pcm_sha256": checksum(baseline),
        "unchanged_foley_pcm_sha256": checksum(foley),
        "pre_scene_pcm_exact": True,
        "dry_tracks_pcm_exact_outside_scene": True,
        "review_tail_matches_export": True,
        "first_changed_frame": first, "last_changed_frame": last,
        "tail_start_frame": tail_start,
        "tail_after_input_ms": (last - end + 1) / 48,
        "device": reviewed["continuity"],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--live", action="store_true", help="Send synthetic metadata to the logged-in Codex provider")
    parser.add_argument("--codex", type=Path)
    parser.add_argument("--model", default="")
    parser.add_argument("--effort", default="low")
    parser.add_argument("--fixtures-only", action="store_true")
    args = parser.parse_args()
    args.root = args.root.resolve()
    (args.root / "temporary").mkdir(parents=True, exist_ok=True)
    paths = fixtures(args.root)
    if args.fixtures_only:
        return
    root = args.root / ("live" if args.live else "replay")
    root.mkdir()
    if args.live:
        binary = (args.codex or Path(shutil.which("codex") or "/usr/bin/false")).resolve(strict=True)
        status = subprocess.run([binary, "login", "status"], capture_output=True, text=True, timeout=15)
        assert status.returncode == 0 and "using ChatGPT" in status.stdout + status.stderr
        provider = root / "codex-scene"
        provider.write_text("#!/bin/sh\nunset CFFIXED_USER_HOME WAVE_DEBUG_DIALOGUE_FIXTURE ECHO_DEBUG_INDEPENDENT_ROOT ECHO_DEBUG_INDEPENDENT_REPORT\n"
                            f"exec {shlex.quote(str(binary))} \"$@\"\n")
        provider.chmod(0o700)
        model = args.model
    else:
        provider = fixture_provider(root)
        model = "wave-local-fixture"
    prepare = launch(args, root, "prepare", ["--edit", *paths], provider, model)
    review = launch(args, root, "review", ["--project", root / "prepare/Original.wave"], provider, model)
    reopen = launch(args, root, "reopen", ["--project", root / "review/Adopted.wave"], provider, model)
    report = {"provider_mode": "live_model" if args.live else "fixture_replay",
              "prepare": prepare, "review": review, "reopen": reopen,
              "pcm": verify(prepare, review, reopen)}
    (root / "verification.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(report["pcm"], ensure_ascii=False))


if __name__ == "__main__":
    main()
