#!/usr/bin/env python3
"""Exercise a real-model re-cut of an original four-stem Rhythm score in Wave."""
import argparse
from array import array
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import subprocess
import wave


SECTIONS = [
    [0, 10_000, "Opening / piano and guitar introduction"],
    [10_000, 20_000, "Theme / first statement"],
    [20_000, 30_000, "Theme / repeated statement"],
    [30_000, 40_000, "Contrasting bridge"],
    [40_000, 45_000, "Theme return / two-bar lead into cadence"],
    [45_000, 50_000, "Closing cadence / protect full ending"],
]
RATE = 48_000
FRAMES_PER_MS = 48
FRAMES_PER_BAR = 120_000
WINDOW_FRAMES = 8 * FRAMES_PER_MS
OPENING_FADE_MS = 3


def sha(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def read(path):
    return json.loads(path.read_text())


def save(path, contents):
    path.write_text(json.dumps(contents, ensure_ascii=False, indent=2) + "\n")


def score_fixture(path):
    manifest = read(path)
    score = manifest["source"]
    assert manifest["schema"] == "rhythm.wave-audio/1" and manifest["request_id"] is None
    assert manifest["frames"] == 50 * RATE
    assert (score["tempo_bpm"], score["first_bar"], score["bar_count"],
            score["meter_numerator"], score["meter_denominator"]) == (96, 0, 20, 4, 4)
    assert sha(path.with_name(score["score_file"])) == score["score_sha256"]
    assert len(manifest["tracks"]) == 4
    for stem in manifest["tracks"]:
        audio = path.with_name(stem["file"])
        assert sha(audio) == stem["sha256"]
        with wave.open(str(audio), "rb") as data:
            assert (data.getnframes(), data.getframerate(),
                    data.getnchannels(), data.getsampwidth()) == (50 * RATE, RATE, 2, 2)
    return {"kind": "rhythm", "manifest": str(path), "title": manifest["title"], "barCount": 20,
            "tempo": 96, "stemCount": 4, "sections": SECTIONS, "keepBars": [5, 19, 20]}


def launch(args, phase, root, source, fixture, resume=None):
    root.mkdir(parents=True, exist_ok=True)
    (root / "delivery").mkdir(exist_ok=True)
    if phase == "review":
        (root / "delivery-before-close").mkdir(exist_ok=True)
    report = root / f"{phase}.json"
    assert not report.exists(), report
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_")) and not key.endswith("_API_KEY")}
    if phase == "review" and not resume:
        executable = Path(args.codex or shutil.which("codex")).resolve(strict=True)
        login = subprocess.run([str(executable), "login", "status"], env=env, check=True,
                               text=True, capture_output=True, timeout=15)
        if "using ChatGPT" not in login.stdout + login.stderr:
            raise RuntimeError("An existing ChatGPT login is required")
        launcher = root / "codex-project"
        launcher.write_text(
            "#!/bin/sh\n"
            "unset WAVE_DEBUG_DIALOGUE_FIXTURE ECHO_DEBUG_INDEPENDENT_ROOT ECHO_DEBUG_INDEPENDENT_REPORT\n"
            f"exec {shlex.quote(str(executable))} \"$@\"\n"
        )
        launcher.chmod(0o700)
        env["WAVE_CODEX_BINARY"] = str(launcher)
    if resume:
        session_home = args.resume_root or root
        assert resume.resolve().is_relative_to((session_home / ".editor-sessions").resolve())
        if session_home != root:
            env["ECHO_DEBUG_EDITOR_SESSION_HOME"] = str(session_home / ".editor-sessions")
        fixture = {**fixture, "resumeReview": True}
    env["TMPDIR"] = str(args.root / "temporary")
    env.update(QT_QPA_PLATFORM="cocoa", WAVE_DEBUG_TEST_PROFILE="1",
               WAVE_DEBUG_ASSISTANT_CASE="rough-cut-rhythm-" + phase,
               WAVE_DEBUG_ASSISTANT_PROVIDER="codex", WAVE_DEBUG_ASSISTANT_MODEL=args.model,
               WAVE_DEBUG_ASSISTANT_EFFORT=args.effort, WAVE_DEBUG_DIALOGUE_FIXTURE=json.dumps(fixture),
               ECHO_DEBUG_INDEPENDENT_ROOT=str(root), ECHO_DEBUG_INDEPENDENT_REPORT=str(report))
    arguments = ["--resume-editor", str(resume)] if resume else [
        "--edit" if phase == "prepare" else "--project", str(source)
    ]
    with (root / f"{phase}.log").open("wb") as log:
        result = subprocess.run([str(args.app), *arguments], env=env, stdout=log,
                                stderr=subprocess.STDOUT, timeout=900)
    status = read(report) if report.is_file() else {}
    if result.returncode or not status.get("ok"):
        raise RuntimeError(f"{root.name}/{phase} [{status.get('stage')}]: {status.get('error', 'no Wave report')}")
    print(root.name, phase, "passed", flush=True)
    return status["facts"]


def read_assembly(path):
    with sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True) as db:
        row = db.execute("select document_json, duration_millis from sound_assembly_revisions "
                         "order by id desc limit 1").fetchone()
    return json.loads(row[0]), row[1]


def kept_intervals(cuts):
    result = []
    cursor = 0
    for cut in cuts:
        if cut["start_ms"] > cursor:
            result.append((cursor, cut["start_ms"]))
        cursor = cut["end_ms"]
    result.append((cursor, 50_000))
    return result


def read_delivery(root, expected_ms, folder="delivery"):
    index, = (root / folder).glob("*/delivery.json")
    doc = read(index)
    assert (doc["startMillis"], doc["frames"], doc["sampleRate"], doc["channels"], doc["bitDepth"]
            ) == (0, expected_ms * FRAMES_PER_MS, RATE, 2, 24)
    assert len(doc["files"]) == 9
    tracks = {}
    for entry in doc["files"]:
        audio = index.with_name(entry["file"])
        with wave.open(str(audio), "rb") as data:
            assert (data.getnframes(), data.getframerate(), data.getnchannels(), data.getsampwidth()
                    ) == (expected_ms * FRAMES_PER_MS, RATE, 2, 3)
        tracks[(entry["type"], entry["name"])] = audio
    assert sum(kind == "track" for kind, _ in tracks) == 4
    return tracks


def pcm_digest(path):
    with wave.open(str(path), "rb") as source:
        return hashlib.sha256(source.readframes(source.getnframes())).hexdigest()


def pcm(path):
    data = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(path), "-f", "s32le", "-acodec", "pcm_s32le", "-"
    ])
    return array("i", data)


def alignment(base, version, cuts, original_stems, stems):
    original, _ = read_assembly(base)
    revised, duration = read_assembly(version)
    assert len(original["tracks"]) == len(revised["tracks"]) == 4
    kept = kept_intervals(cuts)
    assert sum(end - start for start, end in kept) == duration
    assert kept[-1][1] == 50_000 and kept[-1][0] <= 45_000
    assert any(start <= 10_000 and end >= 12_500 for start, end in kept)
    metrics = {}
    for a_track, b_track in zip(original["tracks"], revised["tracks"], strict=True):
        assert a_track["id"] == b_track["id"] and a_track["name"] == b_track["name"]
        original_clip, = a_track["clips"]
        a, b = pcm(original_stems[("track", a_track["name"])]), pcm(stems[("track", b_track["name"])])
        position = 0
        maximum_delta = 0
        joins = []
        opening = None
        for index, ((start, end), clip) in enumerate(zip(kept, b_track["clips"], strict=True)):
            assert clip["assetId"] == original_clip["assetId"] and clip["adjustmentRevisionId"] == 0
            handle_ms = start - clip["sourceStartMillis"]
            assert handle_ms == (8 if position else 0)
            assert clip["timelineStartMillis"] + handle_ms == position and clip["sourceEndMillis"] == end
            opening_fade_ms = OPENING_FADE_MS if index == 0 and start else 0
            assert clip["fadeInMillis"] == handle_ms + opening_fade_ms
            assert clip["fadeOutMillis"] == (8 if index + 1 < len(kept) else 0)
            left = start * FRAMES_PER_MS * 2
            offset = position * FRAMES_PER_MS * 2
            count = (end - start) * FRAMES_PER_MS * 2
            unfaded = count - (WINDOW_FRAMES * 2 if index + 1 < len(kept) else 0)
            first = opening_fade_ms * FRAMES_PER_MS * 2
            if first:
                hard_start = max(abs(sample) for sample in a[left:left + 2]) // 256
                actual_start = max(abs(sample) for sample in b[offset:offset + 2]) // 256
                assert actual_start <= 2, (a_track["name"], actual_start)
                opening = {"removedPrefixMs": start, "fadeMs": opening_fade_ms,
                           "hardStepLsb24": hard_start, "actualStepLsb24": actual_start}
            delta = max(abs(x - y) for x, y in zip(a[left + first:left + unfaded],
                                                   b[offset + first:offset + unfaded], strict=True))
            maximum_delta = max(delta, maximum_delta)
            if position:
                prior_source_end = kept[index - 1][1] * FRAMES_PER_MS * 2
                hard = max(abs(a[left + c] - a[prior_source_end - 2 + c]) for c in range(2)) // 256
                actual = max(abs(b[offset + c] - b[offset - 2 + c]) for c in range(2)) // 256
                joins.append({"frame": offset // 2, "uncrossfadedStepLsb24": hard,
                              "actualStepLsb24": actual})
                assert offset // 2 % FRAMES_PER_BAR == 0
            position += end - start
        # The final 24-bit dither follows the delivery clock. Relocated samples
        # can differ by at most two last bits although their source frames match.
        assert maximum_delta <= 2 * 256, (a_track["name"], maximum_delta / 256)
        metrics[a_track["name"]] = {"outsideFadeMaxDeltaLsb24": maximum_delta // 256, "joins": joins}
        if opening:
            metrics[a_track["name"]]["opening"] = opening
    return metrics


def target_fixture(fixture, seconds):
    return {**fixture, "targetMs": seconds * 1000, "prompt": (
        f"请把这首 Rhythm 四轨原创配乐重剪成精确 {seconds} 秒的版本。"
        "保住原第 5 小节的重拍和原第 19 到 20 小节完整的收尾。"
        "请根据节拍和段落自己选择切点，保持速度与分轨对齐，并解释接缝为什么合适。"
        "只提交一版能在 Wave 对听并采用的重剪。"
    )}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=["all", "prepare", "reference", "review-30", "review-15", "reopen-30", "reopen-15", "compare"])
    parser.add_argument("root", type=Path)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--model", default="gpt-6.3-astra")
    parser.add_argument("--effort", default="high")
    parser.add_argument("--codex")
    parser.add_argument("--resume-editor", type=Path)
    parser.add_argument("--resume-root", type=Path)
    args = parser.parse_args()
    args.root = args.root.resolve()
    args.root.mkdir(parents=True, exist_ok=True)
    (args.root / "temporary").mkdir(exist_ok=True)
    fixture = score_fixture(args.manifest.resolve())
    prepared = args.root / "source"
    base = prepared / "rhythm-prepared.wave"
    if args.phase in ("all", "prepare"):
        prepared.mkdir(exist_ok=True)
        silence = prepared / "Empty editing track.wav"
        with wave.open(str(silence), "wb") as starter:
            starter.setparams((2, 2, RATE, RATE, "NONE", "not compressed"))
            starter.writeframes(bytes(RATE * 4))
        launch(args, "prepare", prepared, silence, fixture)
    if args.phase in ("all", "reference"):
        launch(args, "reference", args.root / "reference", base, fixture)
    for seconds in (30, 15):
        version = args.root / str(seconds)
        options = target_fixture(fixture, seconds)
        if args.phase in ("all", f"review-{seconds}"):
            launch(args, "review", version, base, options, args.resume_editor)
        if args.phase in ("all", f"reopen-{seconds}"):
            launch(args, "reopen", version, version / "rhythm-adopted.wave", options)
    if args.phase in ("all", "compare"):
        original = read_delivery(args.root / "reference", 50_000)
        verified = {}
        for seconds in (30, 15):
            version = args.root / str(seconds)
            review = read(version / "review.json")["facts"]
            reopened = read(version / "reopen.json")["facts"]
            assert review["singleUndoRedo"] and reopened["reopened"]
            assert len(reopened["appliedRanges"]) == len(review["review"]["cuts"])
            stems = read_delivery(version, seconds * 1000)
            prior = read_delivery(version, seconds * 1000, "delivery-before-close")
            assert prior.keys() == stems.keys()
            assert {name: pcm_digest(path) for name, path in prior.items()
                    } == {name: pcm_digest(path) for name, path in stems.items()}
            verified[str(seconds)] = {
                "device": review["musicAB"], "cuts": review["review"],
                "frames": seconds * RATE, "seamsAuditioned": review["seamsAuditioned"],
                "deliveryOutputsIdenticalAfterReopen": len(stems),
                "pcm": alignment(base, version / "rhythm-adopted.wave", review["review"]["cuts"], original, stems),
            }
        save(args.root / "acceptance.json", verified)
        print(json.dumps(verified, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
