#!/usr/bin/env python3
"""Run real Wave native AI workflows on non-user synthetic fixtures.

Model cases require the selected CLI or an authorized Infer Runtime.
The timeline-review and clipboard cases exercise local editing without
a model or microphone. Sound-replace uses fixture dialogue planning and
the configured Wave Sound subscription for one original ambience.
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
    "volume-automation": ("codex", "volume-automation"),
    "clip-gain-batch": ("codex", "clip-gain-batch"),
    "timeline-review": ("fixture", "timeline-review"),
    "sound-replace": ("codex", "sound-replace"),
    "sound-replace-material": ("codex", "sound-replace-material"),
    "denoise-mix": ("fixture", "denoise-mix"),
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


def verify_subscription_files(project: Path, placements=("local", "cloud")) -> dict:
    with sqlite3.connect(project.as_uri() + "?mode=ro", uri=True) as database:
        rows = database.execute("""
            SELECT a.path, g.receipt_json FROM generated_audio_receipts g
            JOIN assets a ON a.id = g.asset_id ORDER BY g.id
        """).fetchall()
        assert [json.loads(row[1])["runtime"]["job"]["placement"] for row in rows] == list(placements)
        audio, encoded_receipt = rows[-1]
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


def verify_dialogue_mix(root: Path) -> dict:
    def pcm(name):
        with wave.open(str(root / name), "rb") as audio:
            assert (audio.getframerate(), audio.getnchannels(), audio.getsampwidth()) == (48000, 2, 3)
            return audio.readframes(audio.getnframes())

    original = pcm("original-mix.wav")
    proposal = pcm("proposal-mix.wav")
    accepted = pcm("accepted-mix.wav")
    assert len(original) == len(accepted) and proposal == accepted, "reopened mix differs from the audition"
    edit_start = 2150 * 48 * 6
    edit_end = 6200 * 48 * 6
    assert original[:edit_start] == accepted[:edit_start], "the mix changed before the edit starts"
    assert original[edit_start:edit_end] != accepted[edit_start:edit_end], "no denoise effect in the edited mix"
    assert pcm("room-tone-before.wav") == pcm("room-tone-after.wav"), "the unedited stem changed"
    return {"reopened_mix_matches_proposal": True, "other_track_samples_unchanged": True}


def verify_volume_mix(root: Path, stems: Path) -> dict:
    def pcm(path):
        with wave.open(str(path), "rb") as audio:
            assert (audio.getframerate(), audio.getnchannels(), audio.getsampwidth()) == (48000, 2, 3)
            assert audio.getnframes() == 384000
            return audio.readframes(audio.getnframes())

    original = pcm(root / "volume-original.wav")
    proposed = pcm(root / "volume-proposed.wav")
    assert proposed == pcm(root / "volume-reopened.wav"), "saved mix differs from the audition"
    start, end = 1000 * 48 * 6, 4500 * 48 * 6
    assert original[:start] == proposed[:start] and original[end:] == proposed[end:]
    assert original[start:end] != proposed[start:end], "rendered signal did not follow the curve"
    manifest = json.loads((stems / "stems.json").read_text())
    assert {entry["type"] for entry in manifest["files"]} == {"track", "bus"}
    stem_data = {entry["type"]: pcm(stems / entry["file"]) for entry in manifest["files"]}

    def level(buffer, offset):
        return int.from_bytes(buffer[offset:offset + 3], "little", signed=True)

    # Stems use individual dither. Read the plateau and both transitions.
    error = max(abs(level(proposed, offset) - sum(level(data, offset) for data in stem_data.values()))
                for offset in range(0, len(proposed), 993))
    assert error <= 4, error
    plateau_steps = range(3600 * 48 * 6, 3900 * 48 * 6, 42)
    original_energy = sum((level(original, offset) - level(stem_data["track"], offset)) ** 2
                          for offset in plateau_steps)
    processed_energy = sum(level(stem_data["bus"], offset) ** 2 for offset in plateau_steps)
    assert original_energy > 0 and processed_energy > 0, "the late plateau must contain background audio"
    measured_db = 10 * math.log10(processed_energy / original_energy)
    assert abs(measured_db + 9) < 0.05, measured_db
    return {"reopened_mix_matches_proposal": True, "outside_range_sample_equal": True,
            "largest_stem_sum_difference_pcm24": error, "duck_plateau_db": round(measured_db, 3)}


def verify_clip_gain_batch(root: Path) -> dict:
    def pcm(name):
        with wave.open(str(root / name), "rb") as stream:
            assert (stream.getframerate(), stream.getnchannels(), stream.getsampwidth()) == (48000, 2, 3)
            return stream.readframes(stream.getnframes())

    original, adopted = pcm("clip-gains-before.wav"), pcm("clip-gains-adopted.wav")
    assert len(original) == len(adopted) and adopted == pcm("clip-gains-reopened.wav")
    second = 48000 * 6
    for start, end in ((0, 1), (3, 7), (9, 10)):
        assert original[start * second:end * second] == adopted[start * second:end * second]
    for start, end in ((1, 3), (7, 9)):
        assert original[start * second:end * second] != adopted[start * second:end * second]
    return {"reopened_pcm_equal": True, "declined_clip_and_outside_samples_equal": True}


def verify_sound_replacement(root: Path) -> dict:
    def pcm(name):
        with wave.open(str(root / name), "rb") as stream:
            assert (stream.getframerate(), stream.getnchannels(), stream.getsampwidth()) == (48000, 2, 3)
            assert stream.getnframes() == 8 * 48000
            return stream.readframes(stream.getnframes())

    original, preview = pcm("sound-original.wav"), pcm("sound-proposed.wav")
    start, end = (millis * 48 * 6 for millis in (2300, 4700))
    assert original[:start] == preview[:start] and original[end:] == preview[end:]
    assert original[start:end] != preview[start:end], "replacement did not change the selected sound"
    assert preview == pcm("sound-reopened.wav"), "the reopened mix differs from the audition"
    assert pcm("sound-other-original.wav") == pcm("sound-other-adopted.wav"), "the other track changed"
    return {"reopened_pcm_equal": True, "outside_range_pcm_equal": True, "other_track_pcm_equal": True}


def exercise(args, name: str) -> dict:
    root = args.root / name
    root.mkdir(exist_ok=False)
    if name == "volume-automation":
        (root / "stems").mkdir()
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
        if case in ("clip-gain-batch", "sound-replace", "sound-replace-material"):
            binary = root / "codex-fixture"
            shutil.copyfile(Path(__file__).parent / "tests" / "wave_test_codex.py", binary)
            binary.chmod(0o700)
            environment.update(WAVE_CODEX_BINARY=str(binary),
                               WAVE_DEBUG_ASSISTANT_MODEL="wave-local-fixture",
                               WAVE_DEBUG_ASSISTANT_EFFORT="low")
        if case in ("sound-replace", "sound-replace-material"):
            for filename, frequency in (("Room bed.wav", 310), ("Other track.wav", 570)):
                source = root / filename
                tone(source, 8, frequency)
                inputs.append(source)
            if case == "sound-replace-material":
                tone(root / "External air.wav", 3, 720)
        elif case == "clip-gain-batch":
            for index, frequency in enumerate((310, 380, 470)):
                source = root / f"Dialogue {chr(65 + index)}.wav"
                if args.speech:
                    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error",
                                    "-ss", f"{index * 0.5:.1f}", "-i", str(args.speech), "-t", "3",
                                    "-c:a", "pcm_s24le", str(source)], check=True)
                else:
                    tone(source, 3, frequency)
                inputs.append(source)
            room = root / "Room bed.wav"
            tone(room, 10, 121)
            inputs.append(room)
        elif case == "denoise-mix":
            if not args.speech:
                raise ValueError("pass a noisy synthetic dialogue WAV longer than 6.7 seconds")
            dialogue = root / "Interview dialogue.wav"
            room = root / "Room tone.wav"
            shutil.copy2(args.speech, dialogue)
            if args.room_tone:
                shutil.copy2(args.room_tone, room)
            else:
                tone(room, 8, 570)
            inputs.extend((dialogue, room))
        elif case not in ("sound", "music", "narration", *GENERATION_SWITCHES):
            source = root / "source.wav"
            tone(source, 8, 310)
            inputs.append(source)
        if name in ("multitrack", "clipboard", "volume-automation"):
            extra = root / "other.wav"
            tone(extra, 8 if name == "volume-automation" else 3, 570)
            inputs.append(extra)
    before = {path: digest(path) for path in inputs}
    if name == "sound-replace-material":
        candidate = root / "External air.wav"
        before[candidate] = digest(candidate)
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
    if name == "sound-replace":
        evidence["packed_subscription"] = verify_subscription_files(project, ("cloud",))
    if name in ("sound-replace", "sound-replace-material"):
        evidence["sample_comparison"] = verify_sound_replacement(root)
    if name == "denoise-mix":
        for source, output in [(root / "reference.wave", "original-mix.wav"), (project, "accepted-mix.wav")]:
            with (root / f"{output}.log").open("wb") as log:
                subprocess.run([str(args.binary), "--editor-stdio", "--render-listening", str(source), str(root / output)],
                               env=environment, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=60)
        evidence["sample_comparison"] = verify_dialogue_mix(root)
    if name == "volume-automation":
        evidence["sample_comparison"] = verify_volume_mix(root, Path(result["facts"]["stemsPath"]))
    if name == "clip-gain-batch":
        evidence["sample_comparison"] = verify_clip_gain_batch(root)
    return evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("cases", nargs="+", choices=(*CASES, *RUNTIME_EDITS))
    parser.add_argument("--binary", type=Path, default=DEFAULT_BINARY)
    parser.add_argument("--speech", type=Path)
    parser.add_argument("--room-tone", type=Path)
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
