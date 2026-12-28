#!/usr/bin/env python3
"""Blind native rehearsal on the saved 45-minute synthetic Wave interview."""

import argparse
from array import array
import hashlib
import json
import math
import os
from pathlib import Path
from random import Random
import shlex
import shutil
import sqlite3
import subprocess
import sys
from tempfile import TemporaryDirectory
import wave


LOCAL = Path(__file__).resolve().parents[2] / ".wave-local-build"
FIXTURE = LOCAL / "verification/progressive-preview-OUPsfb/fixtures"
MATRIX = (
    ("01 Host", 120000, "gain", 6000, 12000, -1200, False),
    ("02 Guest", 330000, "denoise", 5000, 13000, 0, False),
    ("01 Host", 420000, "clean", 0, 0, 0, False),
    ("02 Guest", 450000, "clean", 0, 0, 0, False),
    ("01 Host", 660000, "gain", 9000, 16000, 470, False),
    ("02 Guest", 690000, "denoise", 8000, 15000, 0, True),
    ("01 Host", 840000, "clean", 0, 0, 0, False),
    ("02 Guest", 870000, "clean", 0, 0, 0, False),
)
CONTINUOUS = (
    (38000, 44000, "clean", 0, False),
    (65000, 72000, "gain", -1150, False),
    (97000, 103000, "clean", 0, False),
    (156000, 164000, "denoise", 0, False),
    (215000, 221000, "clean", 0, False),
    (248000, 255000, "gain", 470, False),
    (372000, 380000, "denoise", 0, True),
    (427000, 433000, "clean", 0, False),
)
FRAME_BYTES = 8
FRAMES_PER_MS = 48


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def plant(data, start, end, kind, delta, seed):
    if kind == "clean":
        return
    rng = Random(seed)
    first, last = start * 24, end * 24
    fade = 240
    previous = 0.0
    for sample in range(first, last):
        taper = min(1.0, (sample - first) / fade, (last - sample - 1) / fade)
        if kind == "gain":
            scale = 1 + taper * (10 ** (delta / 2000) - 1)
            value = round(data[sample] * scale)
        else:
            noise = rng.uniform(-1.0, 1.0)
            value = round(data[sample] + taper * 2450 * (noise - previous * 0.7))
            previous = noise
        assert -32768 <= value <= 32767, "fixture injection clipped the speech"
        data[sample] = value


def seed_continuous(root, session):
    inputs = root / "inputs"
    inputs.mkdir(exist_ok=True)
    track = "02 Guest"
    name = "Interview take 09.wav"
    timeline, source_ms, duration = 390000, 180000, 480000
    source = next((session / "media").glob(f"*/{track}.wav"))
    with wave.open(str(source), "rb") as stream:
        assert (stream.getframerate(), stream.getnchannels(), stream.getsampwidth()) == (24000, 1, 2)
        stream.setpos(source_ms * 24)
        data = array("h", stream.readframes(duration * 24))
    assert len(data) == duration * 24 and sys.byteorder == "little"
    for index, (start, end, kind, delta, _) in enumerate(CONTINUOUS):
        plant(data, start, end, kind, delta, 92001 + index)
    with wave.open(str(inputs / name), "wb") as stream:
        stream.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
        stream.writeframes(data.tobytes())
    return [dict(track=track, timeline=timeline, source_ms=source_ms, duration=duration,
                 file=name, start=start, end=end, kind=kind, delta=delta, decline=decline)
            for start, end, kind, delta, decline in CONTINUOUS]


def seed_fixture(root, session):
    inputs = root / "inputs"
    inputs.mkdir(exist_ok=True)
    cases = []
    for index, (track, timeline, kind, start, end, delta, decline) in enumerate(MATRIX):
        source = next((session / "media").glob(f"*/{track}.wav"))
        with wave.open(str(source), "rb") as stream:
            rate = stream.getframerate()
            assert (rate, stream.getnchannels(), stream.getsampwidth()) == (24000, 1, 2)
            stream.setpos(timeline // 60000 * rate * 30)
            data = array("h", stream.readframes(rate * 30))
        assert len(data) == rate * 30 and sys.byteorder == "little"
        plant(data, start, end, kind, delta, 92001 + index)
        name = f"Interview take {index + 1:02d}.wav"
        with wave.open(str(inputs / name), "wb") as stream:
            stream.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            stream.writeframes(data.tobytes())
        cases.append(dict(track=track, timeline=timeline, file=name, kind=kind, start=start,
                          end=end, delta=delta, decline=decline))
    return cases


def exercise(args, phase, project, cases):
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_")) and not key.endswith("_API_KEY")}
    if args.provider == "codex":
        executable = args.codex_binary or shutil.which("codex")
        if not executable:
            raise RuntimeError("The authorized Codex CLI is not installed.")
        login = subprocess.run([str(executable), "login", "status"], env=env,
                               capture_output=True, text=True, timeout=15)
        if "using ChatGPT" not in login.stdout + login.stderr:
            raise RuntimeError("This rehearsal requires the existing ChatGPT login in Codex.")
        launcher = args.root / "codex-blind"
        launcher.write_text("#!/bin/sh\nunset WAVE_DEBUG_DIALOGUE_FIXTURE ECHO_DEBUG_INDEPENDENT_ROOT ECHO_DEBUG_INDEPENDENT_REPORT\n"
                            f"exec {shlex.quote(str(Path(executable).resolve()))} \"$@\"\n")
        launcher.chmod(0o700)
        env["WAVE_CODEX_BINARY"] = str(launcher)
    report = args.root / f"{'review' if phase == 'resume-review' else phase}.json"
    report.unlink(missing_ok=True)
    env.update(QT_QPA_PLATFORM=args.platform, WAVE_DEBUG_TEST_PROFILE="1",
               WAVE_DEBUG_ASSISTANT_CASE="dialogue-" + phase,
               WAVE_DEBUG_ASSISTANT_PROVIDER=args.provider,
               WAVE_DEBUG_ASSISTANT_MODEL=args.model,
               WAVE_DEBUG_ASSISTANT_EFFORT=args.effort,
               WAVE_DEBUG_DIALOGUE_FIXTURE=json.dumps(cases),
               ECHO_DEBUG_INDEPENDENT_ROOT=str(args.root),
               ECHO_DEBUG_INDEPENDENT_REPORT=str(report))
    arguments = ["--resume-editor", str(args.resume_editor)] if phase == "resume-review" else ["--project", str(project)]
    with (args.root / f"{phase}.log").open("wb") as log:
        status = subprocess.run([str(args.app), *arguments], env=env,
                                stdout=log, stderr=subprocess.STDOUT, timeout=720).returncode
    if not report.exists():
        raise RuntimeError(f"Wave exited {status} before writing {report.name}.")
    result = json.loads(report.read_text())
    if status or not result["ok"]:
        raise RuntimeError(f"{phase}, stage {result.get('stage')}: {result.get('error')}. See {report}")
    print(f"{phase}: passed", flush=True)
    return result["facts"]


def pcm_process(path):
    return subprocess.Popen(["ffmpeg", "-v", "error", "-nostdin", "-i", str(path),
                             "-f", "s32le", "-c:a", "pcm_s32le", "-"],
                            stdout=subprocess.PIPE)


def compare_mixes(original, edited, plans, expected=2700000 * FRAMES_PER_MS, tail_millis=60):
    fences = []
    selected_frames = 0
    for edit in sorted(plans, key=lambda value: value["plan"]["start_ms"]):
        plan = edit["plan"]
        selected_frames += (plan["end_ms"] - plan["start_ms"]) * FRAMES_PER_MS
        fences.extend(((plan["start_ms"] * FRAMES_PER_MS, "unchanged"),
                       (plan["end_ms"] * FRAMES_PER_MS, "edited")))
        if tail_millis:
            fences.append((min(expected, (plan["end_ms"] + tail_millis) * FRAMES_PER_MS), "effect_tail"))
    fences.append((expected, "unchanged"))
    before, after = pcm_process(original), pcm_process(edited)
    frame = 0
    edited_differences = 0
    effect_peak = 0
    effect_frames = 0
    last_effect_frame = 0
    try:
        for end, kind in fences:
            assert frame <= end, "repair intervals overlap in this fixture"
            interval_start = frame
            changed = False
            while frame < end:
                count = min(end - frame, 48000)
                a, b = (process.stdout.read(count * FRAME_BYTES) for process in (before, after))
                assert len(a) == len(b) == count * FRAME_BYTES
                if a != b:
                    assert kind != "unchanged", f"unselected PCM changed starting near {frame / 48:.1f} ms"
                    if kind == "edited":
                        changed = True
                    else:
                        left, right = array("i", a), array("i", b)
                        effect_peak = max(effect_peak, max(abs(x - y) for x, y in zip(left, right)))
                        for i in range(0, len(left), 2):
                            if left[i:i + 2] != right[i:i + 2]:
                                effect_frames += 1
                                last_effect_frame = max(last_effect_frame, frame - interval_start + i // 2 + 1)
                frame += count
            if kind == "edited":
                assert changed, "an adopted repair did not change the signal"
                edited_differences += 1
        assert not before.stdout.read(1) and not after.stdout.read(1)
        assert before.wait() == after.wait() == 0
    finally:
        for process in (before, after):
            if process.poll() is None:
                process.kill()
                process.wait()
    if plans:
        assert edited_differences >= len(plans), "repairs did not change the expected signal"
    return {"frames": frame, "unselected_pcm_equal_after_bus_tail": True,
            "outside_selection_pcm_identical": effect_frames == 0,
            "outside_selection_equal_frames": frame - selected_frames - effect_frames,
            "last_bus_tail_difference_ms": round(last_effect_frame / FRAMES_PER_MS, 3),
            "bus_tail_different_frames": effect_frames, "bus_tail_peak_difference_dbfs":
            round(20 * math.log10(effect_peak / 2 ** 31), 2) if effect_peak else None}


def compare_track_probes(root, review):
    pairs = review.get("trackProbes", [])
    if not pairs:
        return []
    results = []
    untouched = set(review["untouchedTrackNames"])
    for pair, bounds, edit in zip(pairs, review["probes"], review["acceptedPlans"], strict=True):
        before, after = (Path(pair[role]).resolve(strict=True) for role in ("before", "after"))
        assert before.is_relative_to(root) and after.is_relative_to(root)
        indexes = [json.loads((folder / "stems.json").read_text()) for folder in (before, after)]
        frames = (bounds["end_ms"] - bounds["start_ms"]) * FRAMES_PER_MS
        for index in indexes:
            assert index["mode"] == "tracks" and index["frames"] == frames
            assert index["sampleRate"] == 48000 and index["channels"] == 2
        offset = bounds["start_ms"]
        plan = edit["plan"]
        selection = {"plan": {"start_ms": plan["start_ms"] - offset, "end_ms": plan["end_ms"] - offset}}
        original, edited = (index["files"] for index in indexes)
        assert len(original) == len(edited) == 12
        tracks = []
        for old, new in zip(original, edited, strict=True):
            assert old["name"] == new["name"]
            unchanged = old["name"] in untouched
            result = compare_mixes(before / old["file"], after / new["file"],
                                   [] if unchanged else [selection], frames, tail_millis=0)
            tracks.append({"track": old["name"], "untouched": unchanged, **result})
        results.append({"start_ms": offset, "end_ms": bounds["end_ms"], "tracks": tracks})
    return results


def render_saved(args, project, output):
    with (args.root / (output + ".log")).open("wb") as log:
        subprocess.run([str(args.app), "--editor-stdio", "--render-listening",
                        str(args.root / project), str(args.root / output)],
                       check=True, timeout=360, stdout=log, stderr=subprocess.STDOUT)


def inspect_continuous_export(root, plans):
    def document(name):
        path = root / name
        with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as database:
            return json.loads(database.execute(
                "select document_json from sound_assembly_revisions order by id desc limit 1"
            ).fetchone()[0])

    before = document("Blind interview.wave")
    after = document("Reviewed interview.wave")
    original_id, = {edit["clip_id"] for edit in plans}
    track = next(track for track in before["tracks"] if any(clip["id"] == original_id for clip in track["clips"]))
    original = next(clip for clip in track["clips"] if clip["id"] == original_id)
    edited = next(candidate for candidate in after["tracks"] if candidate["id"] == track["id"])
    assert [track for track in before["tracks"] if track["id"] != edited["id"]] == [
        track for track in after["tracks"] if track["id"] != edited["id"]
    ], "another track changed its serialized mix"
    start = original["timelineStartMillis"]
    end = start + original["sourceEndMillis"] - original["sourceStartMillis"]
    fragments = sorted((clip for clip in edited["clips"] if start <= clip["timelineStartMillis"] < end),
                       key=lambda clip: clip["timelineStartMillis"])
    by_time = {edit["plan"]["start_ms"]: edit["plan"] for edit in plans}
    assert len(fragments) == 2 * len(plans) + 1, "the continuous clip split more than once per adopted repair"
    cursor = start
    for clip in fragments:
        assert clip["timelineStartMillis"] == cursor, "the edited clip now has a gap or overlap"
        length = clip["sourceEndMillis"] - clip["sourceStartMillis"]
        plan = by_time.pop(cursor, None)
        operations = plan["operations"] if plan else []
        if plan:
            assert cursor + length == plan["end_ms"]
        if any(op["operation"] == "denoise" for op in operations):
            assert clip["assetId"] != original["assetId"] and clip["sourceStartMillis"] == 0
        else:
            assert clip["assetId"] == original["assetId"] and clip["adjustmentRevisionId"] == original["adjustmentRevisionId"]
            assert clip["sourceStartMillis"] == original["sourceStartMillis"] + cursor - start
        gain = next((op["delta_centibels"] for op in operations if op["operation"] == "gain"), None)
        if gain is not None:
            curve = clip["gainEnvelope"]["points"]
            assert clip["gainCentibels"] + curve[len(curve) // 2]["gainCentibels"] == original["gainCentibels"] + gain
        elif not operations:
            assert clip["gainCentibels"] == original["gainCentibels"] and clip.get("gainEnvelope") == original.get("gainEnvelope")
        cursor += length
    assert cursor == end and not by_time
    return {"source_clip_millis": end - start, "parts": len(fragments), "applied_ranges": len(plans),
            "no_duplicate_gain": True, "untouched_track_count": len(after["tracks"]) - 1}


def measure_denoise(args, plans):
    cases = json.loads((args.root / "ground-truth.json").read_text())
    project = args.root / "Reviewed interview.wave"
    reports = []

    def pcm(path, start, duration):
        output = subprocess.check_output(["ffmpeg", "-nostdin", "-v", "error", "-ss", f"{start / 1000:.3f}",
                                          "-i", str(path), "-t", f"{duration / 1000:.3f}",
                                          "-ac", "1", "-ar", "48000", "-f", "f32le", "-"])
        return array("f", output)

    with sqlite3.connect(project.as_uri() + "?mode=ro", uri=True) as database, TemporaryDirectory(dir=args.root) as directory:
        row = database.execute("select document_json from sound_assembly_revisions order by id desc limit 1").fetchone()
        document = json.loads(row[0])
        for edit in plans:
            plan = edit["plan"]
            if not any(op["operation"] == "denoise" for op in plan["operations"]):
                continue
            start, end = plan["start_ms"], plan["end_ms"]
            case = next(case for case in cases if case["kind"] == "denoise"
                        and abs(case["timeline"] + case["start"] - start) <= 1000)
            track = next(track for track in document["tracks"] if track["name"] == case["track"])
            clip = next(clip for clip in track["clips"] if clip["timelineStartMillis"] == start)
            media, = database.execute("select path from assets where id=?", (clip["assetId"],)).fetchone()
            candidate = Path(directory) / "denoised.wav"
            with candidate.open("wb") as output:
                for chunk, in database.execute("select data from editor_project_chunks where path=? order by ordinal", (media,)):
                    output.write(chunk)
            clean_path = next((args.session / "media").glob(f"*/{case['track']}.wav"))
            blind = args.root / "Blind interview.wave"
            with sqlite3.connect(blind.as_uri() + "?mode=ro", uri=True) as source:
                test_path = Path(directory) / "seeded.wav"
                with test_path.open("wb") as output:
                    for chunk, in source.execute("select data from editor_project_chunks where path like ? order by ordinal", ("%/" + case["file"],)):
                        output.write(chunk)
            first = max(start, case["timeline"] + case["start"]) + 50
            last = min(end, case["timeline"] + case["end"]) - 50
            duration = (last - first) // 20 * 20
            original = pcm(clean_path, case.get("source_ms", case["timeline"] // 60000 * 30000) + first - case["timeline"], duration)
            seeded = pcm(test_path, first - case["timeline"], duration)
            repaired = pcm(candidate, first - start, duration)
            assert len(original) == len(seeded) == len(repaired) == duration * FRAMES_PER_MS
            block = 20 * FRAMES_PER_MS
            powers = [tuple(sum(value * value for value in signal[i:i + block]) for signal in (original, seeded, repaired))
                      for i in range(0, len(original), block)]
            powers.sort()
            fifth = len(powers) // 5
            quiet_drop = -10 * math.log10(sum(p[2] for p in powers[:fifth]) / sum(p[1] for p in powers[:fifth]))
            speech_gain = 10 * math.log10(sum(p[2] for p in powers[-fifth:]) / sum(p[0] for p in powers[-fifth:]))
            seeded_error = sum((a - b) ** 2 for a, b in zip(original, seeded))
            repaired_error = sum((a - b) ** 2 for a, b in zip(original, repaired))
            improvement = 10 * math.log10(seeded_error / repaired_error)
            assert quiet_drop > 10 and improvement > 6 and abs(speech_gain) < 1.5, "denoise degraded the seeded speech"
            reports.append({"start_ms": start, "quiet_window_reduction_db": round(quiet_drop, 2),
                            "loud_speech_level_delta_db": round(speech_gain, 2),
                            "error_vs_clean_improvement_db": round(improvement, 2)})
    assert reports, "no selected denoise was measured"
    return reports


def verify(args):
    root = args.root
    review = json.loads((root / "review.json").read_text())["facts"]
    reopen = json.loads((root / "reopen.json").read_text())["facts"]
    assert review["applied"] == reopen["applied"]
    assert review.get("appliedRanges") == reopen.get("appliedRanges")
    if "probes" in review:
        render_saved(args, "Blind interview.wave", "whole-before.wav")
        render_saved(args, "Reviewed interview.wave", "whole-after.wav")
        scope = compare_mixes(root / "whole-before.wav", root / "whole-after.wav", review["acceptedPlans"])
        other, reopened, audition = [], [], []
        for index, bounds in enumerate(review["probes"]):
            frames = (bounds["end_ms"] - bounds["start_ms"]) * FRAMES_PER_MS
            other.append(compare_mixes(root / f"other-before-{index}.flac",
                                       root / f"other-after-{index}.flac", [], frames))
            reopened.append(compare_mixes(root / f"adopted-{index}.flac",
                                          root / f"reopened-{index}.flac", [], frames))
            if review.get("batchAuditioned"):
                audition.append(compare_mixes(root / f"preview-{index}.flac",
                                               root / f"adopted-{index}.flac", [], frames))
    else:
        scope = compare_mixes(root / "before.flac", root / "after.flac", review["acceptedPlans"])
        other = compare_mixes(root / "other-before.flac", root / "other-after.flac", [])
        reopened = compare_mixes(root / "after.flac", root / "reopened.flac", [])
        audition = []
    report = {"review": review, "reopen": reopen, "scope_pcm": scope,
              "untouched_tracks_pcm": other, "saved_reopened_pcm": reopened, "batch_preview_pcm": audition,
              "denoise_quality": measure_denoise(args, review["acceptedPlans"]),
              "individual_track_pcm": compare_track_probes(root, review)}
    if review.get("continuousMillis"):
        report["continuous_clip"] = inspect_continuous_export(root, review["acceptedPlans"])
    (root / "verification.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps({key: report[key] for key in ("scope_pcm", "untouched_tracks_pcm", "saved_reopened_pcm", "batch_preview_pcm")}))
    tail_peak = scope["bus_tail_peak_difference_dbfs"]
    assert tail_peak is None or tail_peak < -55, "repair left a transient outside the reviewed interval"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--app", type=Path, default=LOCAL / "current-debug/Wave.app/Contents/MacOS/Wave")
    parser.add_argument("--base", type=Path, default=FIXTURE / "Interview delivery.wave")
    parser.add_argument("--session", type=Path, default=FIXTURE / "fixture-session")
    parser.add_argument("--phase", choices=("all", "fixture", "review", "reopen", "verify"), default="all")
    parser.add_argument("--provider", choices=("codex", "agy"), default="codex")
    parser.add_argument("--codex-binary", type=Path)
    parser.add_argument("--resume-editor", type=Path, help="Resume the real proposal in this rehearsal's private editor session.")
    parser.add_argument("--model", default="")
    parser.add_argument("--effort", default="")
    parser.add_argument("--continuous", action="store_true", help="Use one eight-minute clip for corrections and controls.")
    parser.add_argument("--platform", choices=("cocoa", "offscreen"), default="cocoa")
    args = parser.parse_args()
    args.root = args.root.resolve()
    args.app = args.app.resolve()
    args.base = args.base.resolve()
    args.root.mkdir(parents=True, exist_ok=True)
    if args.phase in ("all", "fixture"):
        original = checksum(args.base)
        cases = (seed_continuous if args.continuous else seed_fixture)(args.root, args.session)
        (args.root / "ground-truth.json").write_text(json.dumps(cases, indent=2) + "\n")
        exercise(args, "fixture", args.base, cases)
        assert original == checksum(args.base), "original interview project changed"
    if args.phase in ("all", "review", "reopen"):
        cases = json.loads((args.root / "ground-truth.json").read_text())
        if args.phase in ("all", "review"):
            phase = "resume-review" if args.resume_editor else "review"
            exercise(args, phase, args.root / "Blind interview.wave", cases)
        if args.phase in ("all", "reopen"):
            exercise(args, "reopen", args.root / "Reviewed interview.wave", cases)
    if args.phase in ("all", "verify"):
        verify(args)


if __name__ == "__main__":
    main()
