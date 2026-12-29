#!/usr/bin/env python3
"""Exercise the native timeline and delivery dialog with generated test signals."""

import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import resource
import shutil
import sqlite3
import subprocess
import time
import wave

from test_wave_clip_speed import DEFAULT_APP, SAMPLE_RATE, tone


def exercise(app, root, phase, arguments, platform):
    report = root / f"{phase}.json"
    environment = {key: value for key, value in os.environ.items()
                   if not key.startswith(("WAVE_DEBUG_", "ECHO_DEBUG_"))}
    environment.update(QT_QPA_PLATFORM=platform, WAVE_DEBUG_TEST_PROFILE="1",
                       WAVE_DEBUG_ASSISTANT_CASE=f"delivery-{phase}",
                       ECHO_DEBUG_INDEPENDENT_ROOT=str(root), ECHO_DEBUG_INDEPENDENT_REPORT=str(report))
    with (root / f"{phase}.log").open("wb") as log:
        command = [str(app), *map(str, arguments)]
        if phase == "long":
            started = time.monotonic()
            free = shutil.disk_usage(root).free
            peak_disk = 0
            with subprocess.Popen(command, env=environment, stdout=log, stderr=subprocess.STDOUT) as process:
                while process.poll() is None:
                    peak_disk = max(peak_disk, free - shutil.disk_usage(root).free)
                    if time.monotonic() - started > 1800:
                        process.terminate()
                        raise RuntimeError("the native full delivery timed out")
                    try:
                        process.wait(timeout=0.5)
                    except subprocess.TimeoutExpired:
                        pass
                status = process.returncode
        else:
            status = subprocess.run(command, env=environment, stdout=log,
                                    stderr=subprocess.STDOUT, timeout=150).returncode
    if not report.is_file():
        raise RuntimeError(f"{phase} returned {status} without a native report")
    outcome = json.loads(report.read_text())
    if status or not outcome["ok"]:
        raise RuntimeError(f"{phase}, stage {outcome.get('stage')}: {outcome.get('error')}. See {report}")
    facts = outcome["facts"]
    if phase == "long":
        peak_rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
        if os.uname().sysname != "Darwin":
            peak_rss *= 1024
        facts.update(peak_volume_delta_bytes=peak_disk, peak_rss_bytes=peak_rss)
    return facts


def file_pcm(path, frames):
    with wave.open(str(path), "rb") as source:
        assert (source.getframerate(), source.getnchannels(), source.getsampwidth()) == (SAMPLE_RATE, 2, 3)
        assert source.getnframes() == frames, path
        pcm = source.readframes(frames)
        assert any(pcm), f"{path.name} is silent"
        return pcm


def verify_delivery(root, report):
    assert not list((root / "cancelled").iterdir()), "cancel left unpublished or partial outputs"
    package = Path(report["packagePath"])
    manifest = json.loads((package / "delivery.json").read_text())
    assert manifest["schema"] == "wave.delivery/1" and manifest["mode"] == "delivery_package"
    assert manifest["revisionId"] == report["revision"] and manifest["projectId"]
    assert (manifest["startMillis"], manifest["frames"], manifest["sampleRate"],
            manifest["channels"], manifest["bitDepth"], manifest["format"]) == (
                350, 2600 * 48, SAMPLE_RATE, 2, 24, "wav_pcm24")
    files = manifest["files"]
    assert [item["type"] for item in files] == ["master", "bus", "direct_track", "track", "track"]
    assert len(files) == report["fileCount"] == 5
    assert {p.name for p in package.iterdir()} == {"delivery.json", *(item["file"] for item in files)}
    outputs = [file_pcm(package / entry["file"], manifest["frames"]) for entry in files]
    assert outputs[0] == file_pcm(root / "Reference master.wav", manifest["frames"]), "package master changed the mix"
    assert outputs[1] != outputs[3], "the bus fader was omitted"
    assert outputs[2] == outputs[4], "the direct track was routed differently"

    def decode(path):
        return subprocess.check_output(["ffmpeg", "-v", "error", "-nostdin", "-i", str(path),
                                        "-f", "s32le", "-c:a", "pcm_s32le", "-"])

    assert decode(root / "Archive.flac") == decode(root / "Reference master.wav"), "FLAC was not lossless"
    aac = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "a:0",
                                            "-show_entries", "stream=codec_name,channels,sample_rate,duration",
                                            "-of", "json", str(root / "Review.m4a")]))["streams"][0]
    assert (aac["codec_name"], aac["channels"], int(aac["sample_rate"])) == ("aac", 2, SAMPLE_RATE)
    assert abs(float(aac["duration"]) - 2.6) < 0.05, "AAC duration is outside one encoding block"
    return {"files": len(files), "frames_per_file": manifest["frames"], "sample_rate": SAMPLE_RATE,
            "master_pcm_equal": True, "flac_pcm_equal": True, "aac_codec": aac["codec_name"],
            "cancel_left_empty_folder": True}


def validate_pcm24(path, frames, digest=False):
    with wave.open(str(path), "rb") as reader:
        assert (reader.getnframes(), reader.getframerate(), reader.getnchannels(), reader.getsampwidth()) == (
            frames, SAMPLE_RATE, 2, 3,
        ), str(path)
        assert path.stat().st_size >= frames * 6, str(path)
        reader.setpos(frames - 1)
        assert len(reader.readframes(1)) == 6, str(path)
        if digest:
            reader.rewind()
            sha = hashlib.sha256()
            while chunk := reader.readframes(480000):
                sha.update(chunk)
            return sha.hexdigest()
    return None


def verify_long(root, report, reference):
    assert not list((root / "cancelled").iterdir()), "mid-render cancel left partial output"
    package = Path(report["packagePath"])
    manifest = json.loads((package / "delivery.json").read_text())
    files = manifest["files"]
    assert manifest["schema"] == "wave.delivery/1" and manifest["mode"] == "delivery_package"
    assert manifest["revisionId"] == report["revision"] and manifest["startMillis"] == 0
    assert len(files) == report["fileCount"] == 16 and Counter(file["type"] for file in files) == {
        "master": 1, "bus": 3, "track": 12,
    }
    assert {item.name for item in package.iterdir()} == {"delivery.json", *(file["file"] for file in files)}
    frames = report["durationMillis"] * 48
    assert (manifest["frames"], manifest["sampleRate"], manifest["channels"], manifest["bitDepth"]) == (frames, 48000, 2, 24)

    master = None
    for entry in files:
        found = validate_pcm24(package / entry["file"], frames, digest=entry["type"] == "master")
        if found:
            master = found
    same = reference is not None and master == validate_pcm24(reference, frames, digest=True)
    assert reference is None or same, "package master differs from the standalone saved project mix"
    return {"files": len(files), "frames_per_file": frames, "sample_rate": SAMPLE_RATE,
            "master_pcm_sha256": master, "master_matches_reference": same,
            "cancel_left_empty_folder": True,
            "delivery_bytes": sum(path.stat().st_size for path in package.iterdir())}


def verify_edit_during_delivery(app, root, project, platform, reference_app):
    frames = 2700 * SAMPLE_RATE

    def render(executable, source, output):
        with output.with_suffix(".log").open("wb") as log:
            subprocess.run([str(executable), "--editor-stdio", "--render-listening", str(source), str(output)],
                           check=True, timeout=360, stdout=log, stderr=subprocess.STDOUT,
                           env={**os.environ, "QT_QPA_PLATFORM": "offscreen"})
        digest = validate_pcm24(output, frames, digest=True)
        output.unlink()
        return digest

    reference = render(reference_app or app, project, root / "Pinned reference.wav")
    original = saved_arrangement(project)
    cases = {}
    for name, phase in (("idle-1", "edit-idle"), ("during-1", "edit-snapshot"),
                        ("during-2", "edit-snapshot"), ("idle-2", "edit-idle"),
                        ("cancel", "edit-cancel")):
        directory = root / name
        directory.mkdir()
        working = directory / "Edited interview.wave"
        shutil.copy2(project, working)
        facts = exercise(app, directory, phase, ["--project", working], platform)
        assert facts["firstDeviceFrame"] == 1351200 * 48 and facts["device"]["missing_frames"] == 0
        edited = saved_arrangement(working)
        moved, = (clip for track in edited["tracks"] for clip in track["clips"]
                  if clip["id"] == facts["clipId"])
        assert moved["timelineStartMillis"] == facts["clipStart"] == 1349300
        moved["timelineStartMillis"] += 700
        assert edited == original, "editing during delivery changed an unrelated authored field"

        if phase != "edit-idle":
            assert facts["savedRevision"] > facts["pinnedRevision"] and facts["afterPlayback"]["missing_frames"] == 0
            delivery_path = directory / "Pinned mix.wav"
            workspace = Path(json.loads((directory / f"{phase}.json").read_text())["workspace"])
            with sqlite3.connect((workspace / "catalog.sqlite").as_uri() + "?mode=ro", uri=True) as db:
                records = db.execute(
                    "SELECT assembly_revision_id, frame_count FROM sound_assembly_exports WHERE output_path = ?",
                    [str(delivery_path)],
                ).fetchall()
            if phase == "edit-cancel":
                assert facts["deliveryCancelled"] and not delivery_path.exists() and not records
                assert not any(directory.glob("Pinned mix.wav.wave-export.*")), "cancel left an unfinished export"
            else:
                assert records == [(facts["pinnedRevision"], frames)]
                facts["pcm_sha256"] = validate_pcm24(delivery_path, frames, digest=True)
                assert facts["pcm_sha256"] == reference, "a foreground edit changed the queued mix"
                delivery_path.unlink()
        cases[name] = facts

    reopening = root / "reopened"
    reopening.mkdir()
    final_project = root / "during-1" / "Edited interview.wave"
    reopened = exercise(app, reopening, "edit-reopen", ["--project", final_project], platform)
    assert reopened["savedRevision"] == cases["during-1"]["savedRevision"]
    assert reopened["clipStart"] == 1349300 and reopened["firstDeviceFrame"] == 1351200 * 48
    edited = render(app, final_project, root / "Reopened edited master.wav")
    assert edited != reference, "reopening rendered the queued revision instead of the saved edit"
    return {"reference_pcm_sha256": reference, "reopened_edited_pcm_sha256": edited,
            "frames": frames, "cases": cases, "reopened": reopened}


def saved_arrangement(project):
    with sqlite3.connect(project.as_uri() + "?mode=ro", uri=True) as database:
        row = database.execute(
            "SELECT document_json FROM sound_assembly_revisions ORDER BY id DESC LIMIT 1"
        ).fetchone()
    return json.loads(row[0])


def verify_dense_roundtrip(app, root, project, platform, reference_app):
    with project.open("rb") as source:
        original = hashlib.file_digest(source, "sha256").hexdigest()
    edited = exercise(app, root, "dense-roundtrip", ["--project", project], platform)
    assert edited["denseClips"] == 1024 and edited["denseUndoRedo"] and edited["playedThroughRecovery"]

    before = saved_arrangement(project)
    undo_project, moved_project = root / "Dense undo.wave", root / "Dense moved.wave"
    assert saved_arrangement(undo_project) == before, "one undo changed the original arrangement"
    moved_clip, = (clip for track in before["tracks"] for clip in track["clips"]
                   if clip["id"] == edited["movedClipId"])
    assert moved_clip["timelineStartMillis"] == edited["originalStartMillis"]
    moved_clip["timelineStartMillis"] = edited["movedStartMillis"]
    assert saved_arrangement(moved_project) == before, "another authored field changed during the round trip"

    frames = edited["durationMillis"] * (SAMPLE_RATE // 1000)
    hashes = {"after_redo": validate_pcm24(root / "Dense master.wav", frames, digest=True)}
    for key, saved in (("reopened_undo", undo_project), ("reopened_move", moved_project)):
        output = root / key
        output.mkdir()
        reopened = exercise(app, output, "dense-export", ["--project", saved], platform)
        assert reopened["denseClips"] == 1024 and reopened["durationMillis"] == edited["durationMillis"]
        hashes[key] = validate_pcm24(output / "Dense master.wav", frames, digest=True)

    if reference_app is not None:
        for key, saved in (("baseline_original", project), ("baseline_move", moved_project)):
            output = root / (key + ".wav")
            with (root / (key + ".log")).open("wb") as log:
                subprocess.run([str(reference_app), "--editor-stdio", "--render-listening", str(saved), str(output)],
                               check=True, timeout=360, stdout=log, stderr=subprocess.STDOUT)
            hashes[key] = validate_pcm24(output, frames, digest=True)
        assert hashes["baseline_original"] == hashes["reopened_undo"], "undo changed exported samples"
        assert hashes["baseline_move"] == hashes["reopened_move"], "the new build changed exported samples"
    assert hashes["after_redo"] == hashes["reopened_move"], "saving and reopening changed exported samples"
    assert hashes["reopened_move"] != hashes["reopened_undo"], "the saved move did not change the audio"
    with project.open("rb") as source:
        assert original == hashlib.file_digest(source, "sha256").hexdigest(), "the stress fixture changed"
    return {"edit": edited, "frames": frames, "sample_rate": SAMPLE_RATE, "pcm_sha256": hashes,
            "original_fixture_sha256": original}


def verify_interview_viewport(app, root, project, platform):
    with project.open("rb") as source:
        original = hashlib.file_digest(source, "sha256").hexdigest()
    report = exercise(app, root, "interview-viewport", ["--project", project], platform)
    assert report["modeSwitchPreservedView"] and report["tailFirstDeviceMillis"] > 0
    saved = root / "Interview viewport roundtrip.wave"
    assert saved_arrangement(saved) == saved_arrangement(project), "undo changed the saved interview arrangement"
    output = root / "reopened"
    output.mkdir()
    reopened = exercise(app, output, "interview-viewport-reopen", ["--project", saved], platform)
    assert reopened["durationMillis"] == report["durationMillis"] and reopened["clips"] == report["clips"]
    frames = 6 * SAMPLE_RATE
    original_section = validate_pcm24(root / "Interview section.wav", frames, digest=True)
    reopened_section = validate_pcm24(output / "Interview section.wav", frames, digest=True)
    assert original_section == reopened_section, "the saved interview changed the selected range audio"
    with project.open("rb") as source:
        assert original == hashlib.file_digest(source, "sha256").hexdigest(), "the interview fixture changed"
    return {"before_reopen": report, "after_reopen": reopened, "frames": frames,
            "selected_pcm_sha256": original_section, "original_fixture_sha256": original}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    parser.add_argument("--platform", choices=("cocoa", "offscreen"), default="cocoa")
    parser.add_argument("--interview", type=Path, help="Run the complete preset on the saved 45-minute interview.")
    parser.add_argument("--reference-master", type=Path)
    parser.add_argument("--interview-viewport", action="store_true", help="Exercise timeline and waveform switching, tail playback, and reopened range audio.")
    parser.add_argument("--edit-during-delivery", action="store_true",
                        help="Edit, save and reopen the long interview while delivery keeps its pinned revision.")
    parser.add_argument("--dense-project", type=Path, help="Repeat the playback stress test on an existing 1,024-clip fixture.")
    parser.add_argument("--dense-roundtrip", action="store_true", help="Save after undo and redo, reopen each, and compare full exports.")
    parser.add_argument("--reference-app", type=Path, help="Reference Wave executable for rendering the same saved arrangements.")
    args = parser.parse_args()
    if args.dense_roundtrip and not args.dense_project:
        parser.error("--dense-roundtrip requires --dense-project")
    if args.reference_app and not (args.dense_roundtrip or args.edit_during_delivery):
        parser.error("--reference-app requires --dense-roundtrip or --edit-during-delivery")
    if (args.interview_viewport or args.edit_during_delivery) and not args.interview:
        parser.error("--interview-viewport and --edit-during-delivery require --interview")
    root, app = args.root.resolve(), args.app.resolve()
    root.mkdir(parents=True, exist_ok=True)
    if args.dense_project:
        project = args.dense_project.resolve()
        if args.dense_roundtrip:
            reference_app = args.reference_app.resolve() if args.reference_app else None
            result = verify_dense_roundtrip(app, root, project, args.platform, reference_app)
        else:
            result = exercise(app, root, "reopen", ["--project", project], args.platform)
            assert result["denseClips"] == 1024 and result["crossfades"] == 1023 and result["resumedAfterCommit"]
        (root / "verification.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
        print(json.dumps(result, ensure_ascii=False))
        return
    for directory in ("cancelled", "delivery"):
        (root / directory).mkdir(exist_ok=True)
    if args.interview:
        project = args.interview.resolve()
        if args.edit_during_delivery:
            reference_app = args.reference_app.resolve() if args.reference_app else None
            result = verify_edit_during_delivery(app, root, project, args.platform, reference_app)
        elif args.interview_viewport:
            result = verify_interview_viewport(app, root, project, args.platform)
        else:
            render = exercise(app, root, "long", ["--project", project], args.platform)
            result = {**render, "delivery": verify_long(root, render, args.reference_master)}
        (root / "verification.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
        print(json.dumps(result, ensure_ascii=False))
        return
    sources = [root / "01 Dialogue test tone.wav", root / "02 Direct test tone.wav"]
    for path, frequency in zip(sources, (220, 660)):
        tone(path, frequency, 6)
    review = exercise(app, root, "review", ["--edit", *sources], args.platform)
    saved = root / "Dense editing.wave"
    reopened = exercise(app, root, "reopen", ["--project", saved], args.platform)
    assert review["denseUndo"] and reopened["denseClips"] == review["denseClips"] == 1024
    assert reopened["crossfades"] == review["crossfades"] == 1023
    assert all(reopened[case]["samples"] >= 5 for case in ("idle", "panZoom", "dragPreview"))
    result = {**review, "reopened": reopened, "delivery": verify_delivery(root, review)}
    (root / "verification.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
