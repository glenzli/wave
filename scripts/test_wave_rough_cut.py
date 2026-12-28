#!/usr/bin/env python3
"""Exercise real-model rough cuts on a saved interview and original music."""
import argparse
from array import array
import json
import math
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import subprocess
import wave


HERE = Path(__file__).resolve().parents[1]
LOCAL = HERE.parent / ".wave-local-build"
BASE = LOCAL / "verification/progressive-preview-OUPsfb/fixtures/Interview delivery.wave"
RATE = 24000
HOST = "A quiet floor should stay permanently available for study. Do not turn every room into a bookable meeting room."
GUEST = "My main priority is evening access for shift workers. Extend opening hours without cutting the daytime service."
TURNS = [
    (0, 60000, "keep", HOST),
    (1, 90000, "keep", GUEST),
    (0, 300000, "duplicate", HOST),
    (1, 450000, "tangent", "By the way, I tried a lemon scone recipe on Saturday. The glaze needed more sugar, and I burned the first tray."),
    (0, 720000, "keep", "A separate group room can coexist with quiet study. Please keep the soundproof door and let students use the quiet floor without reservations."),
    (1, 930000, "duplicate", GUEST),
    (0, 1260000, "tangent", "Before we get back to the library, my bicycle tire went flat last weekend. I spent an hour deciding between two different pumps."),
    (1, 1770000, "keep", "Evening staffing needs its own budget. Count check-ins after six to see whether the new hours serve people who cannot come during the day."),
    (0, 2280000, "keep", "Survey students in the quiet area after the trial, and keep the policy if they can reliably find a seat and concentrate."),
    (1, 2550000, "keep", "Publish evening attendance and daytime waits side by side. Renew the trial only if visits increase without longer daytime waits."),
]


def save_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def document(project):
    with sqlite3.connect(project.resolve().as_uri() + "?mode=ro", uri=True) as db:
        row = db.execute("SELECT document_json, duration_millis, track_count, clip_count "
                         "FROM sound_assembly_revisions ORDER BY id DESC LIMIT 1").fetchone()
    return json.loads(row[0]), row[1:]


def zeros(output, frames):
    block = b"\0" * (RATE * 2)
    while frames:
        size = min(frames, RATE)
        output.writeframesraw(block[:size * 2])
        frames -= size


def voice(text, name, temporary):
    subprocess.run(["say", "-v", name, "-r", "165", "-o", str(temporary), text], check=True)
    data = array("h", subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(temporary),
                                               "-ar", str(RATE), "-ac", "1", "-f", "s16le", "-"]))
    active = [index for index, value in enumerate(data) if abs(value) > 96]
    return data, active[0], active[-1] + 1


def interview_fixture(root, base):
    program, geometry = document(base)
    assert geometry == (2700000, 12, 344), geometry
    jobs, oracle, tracks = [], [], []
    for number, speaker in enumerate(("Samantha", "Daniel")):
        track = program["tracks"][number]
        name = f"Speaker {number + 1}.wav"
        tracks.append({"track": track["name"], "file": name})
        takes = {item["timelineStartMillis"]: item for item in track["clips"]}
        cursor = 0
        with wave.open(str(root / "inputs" / name), "wb") as output:
            output.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            for channel, time, kind, text in TURNS:
                if channel != number:
                    continue
                clip = takes[time]
                source = clip["sourceStartMillis"]
                pcm, first, last = voice(text, speaker, root / "voice.aiff")
                position = (source + 2000) * RATE // 1000
                assert cursor <= position and position + len(pcm) < clip["sourceEndMillis"] * RATE // 1000
                zeros(output, position - cursor)
                output.writeframesraw(pcm.tobytes())
                cursor = position + len(pcm)
                jobs.append({"file": name, "start": source + 1300, "end": source + 2800 + len(pcm) * 1000 // RATE})
                oracle.append({"track": track["name"], "kind": kind, "text": text,
                               "start": time + 2000 + first * 1000 // RATE,
                               "end": time + 2000 + (last * 1000 + RATE - 1) // RATE})
            zeros(output, max(item["sourceEndMillis"] for item in track["clips"]) * RATE // 1000 - cursor)
    (root / "voice.aiff").unlink()
    save_json(root / "interview.json", {"kind":"interview", "tracks":tracks, "jobs":jobs,
              "prompt":"Review the two-person interview for whole repeated statements and obvious off-topic detours. Keep each speaker's first statement of their position, unique evidence, nuances and the ending. Use only the timed evidence, and propose individual removable passages with a brief reason for each. Do not suggest gain edits or rewrite dialogue."})
    save_json(root / "oracle.json", oracle)


def music_fixture(root):
    # Original pitched stems on a 120 BPM grid. The two refrain statements use
    # the same PCM, giving the edit an exact test for bar and stem alignment.
    names = ["Keys", "Bass", "Percussion", "Lead"]
    tracks = [{"file": name + ".wav", "track": name} for name in names]
    harmony = [(57, 60, 64), (53, 57, 60), (55, 59, 62), (52, 55, 59)]
    melody = [76, 74, 72, 79, 77, 72, 74, 67, 71, 74, 76, 69, 72, 71, 67, 64]
    frequency = lambda note: 440 * 2 ** ((note - 69) / 12)
    for stem, entry in enumerate(tracks):
        buffers = []
        for bar in range(16):
            phase = bar - 4 if 10 <= bar < 14 else bar
            chord = harmony[phase % 4]
            notes = [frequency(note) for note in chord]
            bass = frequency(chord[0] - 12)
            lead = [frequency(melody[(phase * 3 + step) % len(melody)]) for step in range(4)]
            samples = array("h")
            for frame in range(2 * RATE):
                t = frame / RATE
                beat = int(t * 2)
                elapsed = t - beat / 2
                edge = min(1.0, t * 80, (2 - t) * 80)
                attack = min(1.0, elapsed * 160)
                if stem == 0:
                    value = sum(math.sin(math.tau * note * t) for note in notes) * 0.035
                elif stem == 1:
                    value = math.sin(math.tau * bass * elapsed) * attack * math.exp(-elapsed * 4) * 0.17
                elif stem == 2:
                    pitch = 52 + 15 * (beat % 2)
                    value = math.sin(math.tau * pitch * elapsed) * attack * math.exp(-elapsed * 29) * 0.21
                else:
                    value = math.sin(math.tau * lead[beat] * elapsed) * attack * math.exp(-elapsed * 7) * 0.095
                samples.append(round(value * edge * 32767))
            buffers.append(samples.tobytes())
        assert buffers[6:10] == buffers[10:14]
        with wave.open(str(root / "inputs" / entry["file"]), "wb") as output:
            output.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            for block in buffers:
                output.writeframesraw(block)
    sections = [[0,4000,"Introduction"],[4000,12000,"Verse"],[12000,20000,"Refrain first statement"],
                [20000,28000,"Refrain second statement"],[28000,32000,"Ending"]]
    save_json(root / "music.json", {"kind":"music", "tracks":tracks, "jobs":[], "sections":sections,
              "prompt":"Shorten this music arrangement by keeping one refrain statement. Keep the introduction, verse, and ending. Use the exact named section boundaries so all stems stay on the bar grid. Propose one project ripple cut and explain the musical decision."})


def launch(args, phase, fixture):
    root = args.root
    report = root / (phase + ".json")
    assert not report.exists(), report
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_")) and not key.endswith("_API_KEY")}
    if args.resume_editor:
        assert phase.endswith("review") or phase == "interview-prepare"
        assert args.resume_editor.resolve().is_relative_to(root / ".editor-sessions")
        fixture = {**fixture, "resumeReview": phase.endswith("review"), "resumePrepare": phase == "interview-prepare"}
    elif phase.endswith("review"):
        executable = Path(args.codex or shutil.which("codex")).resolve(strict=True)
        login = subprocess.run([str(executable), "login", "status"], env=env, capture_output=True, text=True, timeout=15)
        if "using ChatGPT" not in login.stdout + login.stderr:
            raise RuntimeError("An existing ChatGPT login is required for this benchmark")
        launcher = root / "codex-blind"
        launcher.write_text("#!/bin/sh\nunset WAVE_DEBUG_DIALOGUE_FIXTURE ECHO_DEBUG_INDEPENDENT_ROOT ECHO_DEBUG_INDEPENDENT_REPORT\n"
                            f"exec {shlex.quote(str(executable))} \"$@\"\n")
        launcher.chmod(0o700)
        env["WAVE_CODEX_BINARY"] = str(launcher)
    env.update(QT_QPA_PLATFORM="cocoa", WAVE_DEBUG_TEST_PROFILE="1", WAVE_DEBUG_ASSISTANT_CASE="rough-cut-" + phase,
               WAVE_DEBUG_ASSISTANT_PROVIDER="codex", WAVE_DEBUG_ASSISTANT_MODEL=args.model,
               WAVE_DEBUG_ASSISTANT_EFFORT=args.effort,
               WAVE_DEBUG_DIALOGUE_FIXTURE=json.dumps(fixture), ECHO_DEBUG_INDEPENDENT_ROOT=str(root),
               ECHO_DEBUG_INDEPENDENT_REPORT=str(report))
    if args.resume_editor:
        arguments = ["--resume-editor", str(args.resume_editor.resolve())]
    elif phase == "interview-prepare":
        arguments = ["--project", str(args.base)]
    elif phase == "music-prepare":
        arguments = ["--edit", *(str(root / "inputs" / track["file"]) for track in fixture["tracks"])]
    else:
        name = "prepared" if phase.endswith("review") else "adopted"
        arguments = ["--project", str(root / f"{fixture['kind']}-{name}.wave")]
    with (root / f"{phase}.log").open("wb") as log:
        status = subprocess.run([str(args.app), *arguments], env=env, stdout=log, stderr=subprocess.STDOUT, timeout=900).returncode
    result = json.loads(report.read_text()) if report.exists() else {}
    if status or not result.get("ok"):
        raise RuntimeError(f"{phase} stage {result.get('stage')}: {result.get('error', 'Wave did not report')}")
    print(phase, "passed", flush=True)


def clip_geometry(track):
    return sorted((item["assetId"], item["adjustmentRevisionId"], item["sourceStartMillis"],
                   item["sourceEndMillis"], item["timelineStartMillis"]) for item in track["clips"])


def project_expected(track, removed):
    expected = []
    for asset, revision, source_start, source_end, placement in clip_geometry(track):
        tail = placement + source_end - source_start
        cursor = placement
        for start, end in removed:
            if cursor >= tail or start >= tail:
                break
            if end > cursor:
                if start > cursor:
                    shift = sum(b - a for a, b in removed if b <= cursor)
                    expected.append((asset, revision, source_start + cursor - placement,
                                     source_start + start - placement, cursor - shift))
                cursor = max(cursor, end)
        if cursor < tail:
            shift = sum(b - a for a, b in removed if b <= cursor)
            expected.append((asset, revision, source_start + cursor - placement, source_end, cursor - shift))
    return sorted(expected)


def overlap(left, right):
    return max(0, min(left[1], right[1]) - max(left[0], right[0]))


def expected_markers(markers, removed):
    def relocate(time):
        return time - sum(max(0, min(time, end) - start) for start, end in removed)

    expected = []
    for marker in markers:
        start = marker["startMillis"]
        old_end = marker.get("endMillis")
        end = relocate(old_end) if old_end is not None else None
        if end is not None and end == relocate(start):
            continue
        if end is None and any(left <= start < right for left, right in removed):
            continue
        expected.append((marker["id"], marker["name"], relocate(start), end))
    return sorted(expected)


def verify(root, kind):
    review = json.loads((root / f"{kind}-review.json").read_text())
    reopen = json.loads((root / f"{kind}-reopen.json").read_text())
    assert review["ok"] and reopen["ok"] and reopen["facts"]["reopened"]
    facts = review["facts"]
    assert facts["singleUndoRedo"] and facts["deviceAuditions"] == 2 * len(facts["proposed"])
    approved, proposed = facts["accepted"], facts["proposed"]
    assert approved and all(cut in proposed for cut in approved)
    removed = sorted((cut["start_ms"], cut["end_ms"]) for cut in approved)
    reopened_ranges = sorted((cut["startMs"], cut["endMs"]) for cut in reopen["facts"]["appliedRanges"])
    assert reopened_ranges == removed
    before, original = document(root / f"{kind}-prepared.wave")
    after, edited = document(root / f"{kind}-adopted.wave")
    assert edited[0] == original[0] - sum(end - start for start, end in removed), (original, edited, removed)
    assert edited[0] == reopen["facts"]["durationMillis"]
    assert edited[1] == original[1] == (12 if kind == "interview" else 4)
    assert [track["id"] for track in before["tracks"]] == [track["id"] for track in after["tracks"]]
    for old, new in zip(before["tracks"], after["tracks"], strict=True):
        assert clip_geometry(new) == project_expected(old, removed), f"Track offset or source range changed unexpectedly on {old['name']}"
    assert expected_markers(after.get("markers", []), []) == expected_markers(before.get("markers", []), removed)
    result = {"kind": kind, "provider": facts["provider"], "model": facts["model"], "tracks": edited[1],
              "before_ms": original[0], "after_ms": edited[0], "before_clips": original[2], "after_clips": edited[2],
              "approved": approved, "proposed": proposed, "device_auditions": facts["deviceAuditions"],
              "single_undo_redo": True, "saved_reopened": True, "all_track_ranges_match": True, "markers_match": True}
    if kind == "interview":
        assert original == (2700000, 12, 344)
        truth = json.loads((root / "oracle.json").read_text())
        result["protected_turns"] = sum(item["kind"] == "keep" for item in truth)
        found = []
        for cut in proposed:
            span = cut["start_ms"], cut["end_ms"]
            assert not any(overlap(span, (line["start"], line["end"])) for line in truth if line["kind"] == "keep"), cut
            eligible = [line for line in truth if line["kind"] != "keep" and
                        overlap(span, (line["start"], line["end"])) >= 0.9 * (line["end"] - line["start"])]
            assert eligible, cut
            for line in eligible:
                found.append({"kind": line["kind"], "adopted": cut in approved,
                              "relative_start_ms": span[0] - line["start"], "relative_end_ms": span[1] - line["end"]})
        assert {item["kind"] for item in found} == {"duplicate", "tangent"}, found
        result["matched_utterances"] = found
        result["speaker_passages"] = len(facts["passages"])
    else:
        assert len(removed) == 1 and removed[0] in ((12000, 20000), (20000, 28000)), removed
        assert all(start % 2000 == end % 2000 == 0 for start, end in removed)
        result["bar_aligned"] = True
    save_json(root / f"{kind}-verification.json", result)
    print(kind, "geometry and content verified", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("phase", choices=("fixtures", *(f"{kind}-{phase}" for kind in ("interview", "music")
                                                         for phase in ("prepare", "review", "reopen", "verify"))))
    parser.add_argument("--app", type=Path, default=LOCAL / "current-debug/Wave.app/Contents/MacOS/Wave")
    parser.add_argument("--base", type=Path, default=BASE)
    parser.add_argument("--model", default="")
    parser.add_argument("--effort", default="")
    parser.add_argument("--codex")
    parser.add_argument("--resume-editor", type=Path)
    args = parser.parse_args()
    args.root = args.root.resolve()
    if args.phase == "fixtures":
        (args.root / "inputs").mkdir(parents=True)
        interview_fixture(args.root, args.base)
        music_fixture(args.root)
    elif args.phase.endswith("-verify"):
        verify(args.root, args.phase.split("-")[0])
    else:
        fixture = json.loads((args.root / (args.phase.split("-")[0] + ".json")).read_text())
        launch(args, args.phase, fixture)


if __name__ == "__main__":
    main()
