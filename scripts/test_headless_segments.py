#!/usr/bin/env python3
"""Actual saved single-source timeline through original CLI and optional Qt stdio.
All media/catalogs are synthetic. No GUI, inference, devices or benchmark.
Direct SQL only creates/drops a fault trigger inside this consumer's own Catalog.
"""
import argparse
import copy
import json
import math
import os
from pathlib import Path
import platform
import sqlite3
import struct
import subprocess
import wave
from test_editor_stdio import Client, pcm, sha
from test_headless_editor import CliClient
from test_editor_stdio_composition import assert_same_quantized_audio


def segment(start, end, state="audible", gain=0, fade_in=0, fade_out=0,
            in_curve="linear", out_curve="linear", gap=0):
    return {"source_start_millis": start, "source_end_millis": end, "state": state,
            "gain_centibels": gain, "fade_in_millis": fade_in, "fade_out_millis": fade_out,
            "fade_in_curve": in_curve, "fade_out_curve": out_curve, "gap_after_millis": gap}


def fixture(path):
    # Time-varying level distinguishes Original coordinates from result coordinates.
    with wave.open(str(path), "wb") as output:
        output.setparams((1, 2, 44100, 0, "NONE", "not compressed"))
        output.writeframes(b"".join(struct.pack("<h", round(
            (2500 + 500 * index / 44100) * math.sin(2 * math.pi * 440 * index / 44100)))
            for index in range(4 * 44100)))


def left_samples(path):
    data = pcm(path)
    return [int.from_bytes(data[index:index+3], "little", signed=True)
            for index in range(0, len(data), 6)]


def curve(progress, name):
    if name == "linear":
        return progress
    if name == "smooth":
        return progress * progress * (3 - 2 * progress)
    return math.sin(math.pi * progress / 2)


def assert_source_projection(reference_path, result_path):
    source, actual = left_samples(reference_path), left_samples(result_path)
    assert len(source) == 192000 and len(actual) == 184800, (len(source), len(actual))
    checks = []
    # Independently selected plateau and quarter-fade windows avoid native 5ms joins.
    for source_start, result_start, span, gain, fade_in, fade_out, inc, outc in [
        (0, 0, 800, -600, 100, 50, "smooth", "equal_power"),
        (1600, 1400, 1200, 300, 100, 100, "equal_power", "smooth"),
        (2800, 2600, 1200, -200, 100, 100, "linear", "linear"),
    ]:
        for offset in (25, 300, span - 25):
            expected = 10 ** (gain / 2000)
            if offset < fade_in:
                expected *= curve(offset / fade_in, inc)
            if span - offset <= fade_out:
                expected *= curve((span - offset) / fade_out, outc)
            first = (source_start + offset) * 48
            second = (result_start + offset) * 48
            original = source[first-24:first+24]
            observed = actual[second-24:second+24]
            ratio = sum(a*b for a, b in zip(original, observed)) / sum(a*a for a in original)
            assert abs(ratio - expected) < 0.005, (source_start, offset, ratio, expected)
            checks.append({"source_ms": source_start + offset, "result_ms": result_start + offset,
                           "expected_gain": expected, "measured_gain": ratio})
    # Hidden + first two gaps collapse into 175ms silence; muted retains 400ms.
    # Check interiors; dither can contribute one quantization bit to a zero signal.
    silent = [(805, 970), (980, 1370), (1380, 1395), (3805, 3845)]
    for start, end in silent:
        maximum = max(abs(value) for value in actual[start*48:end*48])
        assert maximum <= 2, (start, end, maximum)
    return {"frames": len(actual), "gain_and_three_curve_checks": checks,
            "silence_result_ms": silent, "silence_tolerance_pcm24_lsb": 2}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--desktop-app", type=Path)
    args = parser.parse_args()
    cli, root = args.cli.resolve(strict=True), args.output.resolve()
    app = args.desktop_app.resolve(strict=True) if args.desktop_app else None
    root.mkdir(parents=True, exist_ok=False)
    clients, records = [], []
    report = {"binary": str(cli), "binary_sha256": sha(cli), "platform": platform.platform(),
              "desktop_binary": str(app) if app else None, "desktop_sha256": sha(app) if app else None,
              "input_sample_rate": 44100, "input_frames": 176400, "inference_jobs": 0,
              "gui_started": False, "benchmark": False, "tests": records}

    def client(label, **kwargs):
        value = CliClient(cli, root, label, **kwargs)
        clients.append(value)
        return value

    def rejected(value, code=None):
        assert value["ok"] is False, value
        if code:
            assert value["error"]["code"] == code, value

    def transport(host, base):
        cap = host.send({"command": "capabilities"})
        assert cap["max_request_bytes"] == 65536
        assert cap["parameter_contracts"]["segments"]["maximum_count"] == 128
        line = b'{"command":"snapshot"}'
        assert host.raw(line + b" " * (65536 - len(line)))["base"] == base
        rejected(host.raw(b"x" * 65537), "request_too_large")
        assert host.send({"command": "snapshot"})["base"] == base
        values = [segment(index*4000//128, (index+1)*4000//128,
                          in_curve="equal_power", out_curve="equal_power") for index in range(128)]
        request = {"command": "preview", "base": base, "gain_centibels": 0, "segments": values}
        size = len(json.dumps(request, separators=(",", ":")).encode())
        assert 16384 < size < 65536, size
        rendered = host.send(request)
        assert rendered["ok"] and rendered["audio"]["frame_count"] == 192000, rendered
        return {"full_128_segment_request_bytes": size, "rendered_frames": 192000}

    try:
        source = root / "合成 Original # segments.wav"
        fixture(source)
        source_hash = sha(source)
        report["input_sha256"] = source_hash
        first = client("segments", source=source)
        assert first.ready["ok"], first.ready
        snapshot = first.ready["snapshot"]
        base, session = snapshot["base"], Path(snapshot["session_root"])
        records.append({"test": "bounded_complete_128_segment_cli_request_and_transport_recovery", "status": "pass",
                        **transport(first, base)})
        rows = [segment(0, 800, gain=-600, fade_in=100, fade_out=50,
                        in_curve="smooth", out_curve="equal_power", gap=100),
                segment(800, 1200, "hidden", gain=-300, fade_in=50, fade_out=50, gap=75),
                segment(1200, 1600, "muted", gain=300, fade_in=50, gap=25),
                segment(1600, 2800, gain=300, fade_in=100, fade_out=100,
                        in_curve="equal_power", out_curve="smooth"),
                segment(2800, 4000, gain=-200, fade_in=100, fade_out=100, gap=50)]
        parameters = {"base": base, "gain_centibels": 0, "segments": rows}
        invalid = []
        for field, value in [("state", "deleted"), ("state", 0), ("fade_in_curve", "unknown"),
                             ("gain_centibels", -2401), ("fade_in_millis", 801),
                             ("gap_after_millis", 3600001), ("source_start_millis", 1), ("extra", 0)]:
            changed = copy.deepcopy(rows)
            changed[0][field] = value
            invalid.append(changed)
        missing = copy.deepcopy(rows)
        del missing[0]["gain_centibels"]
        invalid.extend([missing, [], rows[:4], rows*26,
                        [segment(0, 4000, "hidden")], [segment(0, 4001)]])
        hidden_bad = copy.deepcopy(rows)
        hidden_bad[1]["gain_centibels"] = 1201
        invalid.append(hidden_bad)
        before_catalog = sha(session / "catalog.sqlite")
        for values in invalid:
            rejected(first.send(dict(parameters, segments=values, command="apply", request_key="invalid")))
        duplicate = json.dumps(dict(parameters, command="validate"), separators=(",", ":"))
        duplicate = duplicate.replace('"state":"audible"', '"state":"audible","state":"hidden"', 1)
        rejected(first.raw(duplicate.encode()))
        assert sha(session / "catalog.sqlite") == before_catalog
        assert first.send({"command": "snapshot"})["base"] == base
        silent = first.send({"command": "preview", "base": base, "gain_centibels": 0,
                             "segments": [segment(0, 4000, "hidden", gap=25)]})
        assert silent["ok"] and silent["audio"]["frame_count"] == 1200, silent
        assert max(abs(value) for value in left_samples(silent["output_path"])) <= 2
        records.append({"test": "strict_full_snapshot_invalid_inaudible_parameters_atomic_and_hidden_gap_only", "status": "pass"})
        original = first.send({"command": "preview", "base": base, "gain_centibels": 0})
        plan = first.send(dict(parameters, command="validate"))
        preview = first.send(dict(parameters, command="preview"))
        assert original["ok"] and plan["ok"] and preview["ok"], (original, plan, preview)
        assert plan["planned_output_duration_millis"] == 3850
        assert preview["proposed_graph_hash_blake3"] == plan["proposed_graph_hash_blake3"]
        assert sha(session / "catalog.sqlite") == before_catalog
        measurement = assert_source_projection(original["output_path"], preview["output_path"])
        cache = session / "cache/tool-previews"
        before_cache = sorted(str(path) for path in cache.iterdir())
        cancelled = first.send({"command": "preview", "base": base, "gain_centibels": 0, "timeout_ms": 1,
                                "segments": [segment(0, 4000, gap=3600000)]})
        rejected(cancelled, "render_cancelled")
        assert sorted(str(path) for path in cache.iterdir()) == before_cache
        records.append({"test": "actual_original_coordinates_hidden_muted_gaps_gain_all_curves_and_cancel_cleanup",
                        "status": "pass", **measurement})
        request = dict(parameters, command="apply", request_key="segments",
                       expected_graph_hash_blake3=plan["proposed_graph_hash_blake3"])
        drift = copy.deepcopy(request)
        drift["segments"][0]["fade_in_curve"] = "equal_power"
        rejected(first.send(drift), "reviewed_graph_conflict")
        saved = first.send(request)
        assert saved["ok"] and first.send(request) == saved, saved
        rejected(first.send(drift), "request_key_conflict")
        rejected(first.send(dict(request, request_key="stale")), "base_conflict")
        preserved = first.send({"command": "validate", "base": saved["base"], "gain_centibels": -100,
                                "low_cut_hertz": 80})
        assert preserved["ok"] and preserved["controls"]["segments"] == rows, preserved
        equalizer = copy.deepcopy(snapshot["edit_context"]["current_controls"]["equalizer"])
        equalizer["enabled"] = True
        equalizer["bands"][2].update(enabled=True, filter_kind="bell", frequency_hertz=440,
                                     q_hundredths=100, gain_centibels=-600)
        tone = first.send({"command": "preview", "base": saved["base"], "gain_centibels": 0,
                           "low_cut_hertz": 80, "equalizer": equalizer})
        assert tone["ok"] and tone["controls"]["segments"] == rows, tone
        assert tone["audio"]["frame_count"] == 184800
        a = left_samples(preview["output_path"])[300*48:700*48]
        b = left_samples(tone["output_path"])[300*48:700*48]
        tone_db = 10 * math.log10(sum(value*value for value in b) / sum(value*value for value in a))
        assert -6.2 < tone_db < -5.8, tone_db
        assert first.send({"command": "snapshot"})["base"] == saved["base"]
        records.append({"test": "tone_preview_consumes_saved_segments_without_replacement", "status": "pass",
                        "measured_440hz_bell_decibels": tone_db, "frames": 184800})
        first.close()
        reopened = client("resume", resume=session)
        assert reopened.ready["snapshot"]["base"] == saved["base"]
        assert reopened.ready["snapshot"]["edit_context"]["current_controls"]["segments"] == rows
        assert reopened.send(request) == saved
        delivery = {"command": "export", "request_key": "delivery", "base": saved["base"],
                    "destination": str(root / "segmented.wav")}
        exported = reopened.send(delivery)
        assert exported["ok"] and exported["audio"]["frame_count"] == 184800, exported
        maximum = assert_same_quantized_audio(pcm(exported["output_path"]), pcm(preview["output_path"]))
        assert reopened.send(delivery) == exported
        original_owned = next((session / "media").rglob("*.wav"))
        original_hash = sha(original_owned)
        aliases = [root / "original-symlink.wav", root / "original-hardlink.wav"]
        aliases[0].symlink_to(original_owned)
        os.link(original_owned, aliases[1])
        for index, path in enumerate([source, original_owned, *aliases, Path(exported["output_path"])]):
            rejected(reopened.send(dict(delivery, request_key=f"protected-{index}", destination=str(path))))
        records.append({"test": "review_guard_cas_exact_replay_resume_export_and_original_aliases", "status": "pass",
                        "preview_export_max_pcm24_lsb": maximum})
        trim = {"start_millis": 200, "end_millis": 3800}
        rejected(reopened.send({"command": "apply", "request_key": "trim-only", "base": saved["base"],
                               "gain_centibels": 0, "trim": trim}))
        replacement = [segment(200, 1600, gain=-300, fade_in=25, fade_out=50,
                               in_curve="smooth", out_curve="equal_power", gap=20),
                       segment(1600, 2200, "hidden", gap=30), segment(2200, 2600, "muted"),
                       segment(2600, 3800, gap=10)]
        joint = {"base": saved["base"], "gain_centibels": 0, "trim": trim,
                 "fades": {"in_millis": 10, "out_millis": 10}, "segments": replacement}
        joint_plan = reopened.send(dict(joint, command="validate"))
        joint_preview = reopened.send(dict(joint, command="preview"))
        assert joint_plan["ok"] and joint_preview["ok"], (joint_plan, joint_preview)
        assert joint_plan["planned_output_duration_millis"] == 3060
        assert joint_preview["audio"]["frame_count"] == 146880
        assert joint_preview["proposed_graph_hash_blake3"] == joint_plan["proposed_graph_hash_blake3"]
        second = reopened.send(dict(joint, command="apply", request_key="joint",
                                    expected_graph_hash_blake3=joint_plan["proposed_graph_hash_blake3"]))
        assert second["ok"], second
        assert reopened.send(request) == saved
        export2 = dict(delivery, request_key="joint-delivery", base=second["base"],
                       destination=str(root / "joint.wav"))
        delivered2 = reopened.send(export2)
        assert delivered2["ok"], delivered2
        assert_same_quantized_audio(pcm(delivered2["output_path"]), pcm(joint_preview["output_path"]))
        conversion = reopened.send(dict(export2, request_key="flac", destination=str(root / "joint.flac"),
                                         profile={"format": "flac24", "sample_rate": 44100, "channels": 1}))
        assert conversion["ok"] and conversion["audio"]["frame_count"] == 134946, conversion
        probe = json.loads(subprocess.run([str(cli), "probe", conversion["output_path"], "--json"],
                           capture_output=True, text=True, timeout=15, check=True).stdout)
        (root / "converted-probe.json").write_text(json.dumps(probe, indent=2))
        records.append({"test": "atomic_trim_replacement_saved_graph_and_44100_mono_delivery", "status": "pass"})
        handoff = reopened.send({"command": "handoff", "request_key": "project", "base": second["base"],
                                 "destination": str(root / "segments.echo")})
        assert handoff["ok"], handoff
        with sqlite3.connect(session / "catalog.sqlite") as database:
            database.execute("CREATE TRIGGER fail_segments_export BEFORE INSERT ON render_exports BEGIN SELECT RAISE(ABORT,'synthetic segmented publication failure'); END")
        recovery_request = dict(export2, request_key="recover", destination=str(root / "recover.wav"))
        partial = reopened.send(recovery_request)
        rejected(partial, "pending_export")
        assert partial["status"] == "published_unrecorded" and partial["retain_candidate"], partial
        candidate, published = Path(partial["candidate_path"]), Path(partial["output_path"])
        assert os.path.samefile(candidate, published)
        published_hash = sha(published)
        rejected(reopened.send({"command": "apply", "request_key": "blocked", "base": second["base"],
                                "gain_centibels": 0}), "pending_export")
        reopened.close()
        recovery = client("recovery", resume=session)
        assert recovery.ready["snapshot"]["pending_export_request_key"] == "recover"
        with sqlite3.connect(session / "catalog.sqlite") as database:
            database.execute("DROP TRIGGER fail_segments_export")
        recovered = recovery.send(recovery_request)
        assert recovered["ok"] and sha(published) == published_hash and not candidate.exists(), recovered
        assert recovery.send(recovery_request) == recovered
        assert recovery.send(export2) == delivered2
        recovery.close()
        returned = client("project-return", project=Path(handoff["output_path"]),
                          project_hash=handoff["output_hash_blake3"])
        returned_snapshot = returned.ready["snapshot"]
        assert returned_snapshot["base"]["session_id"] != second["base"]["session_id"]
        assert returned_snapshot["base"]["graph_hash_blake3"] == second["base"]["graph_hash_blake3"]
        assert returned_snapshot["edit_context"]["current_controls"]["segments"] == replacement
        returned_preview = returned.send({"command": "preview", "base": returned_snapshot["base"], "gain_centibels": 0})
        assert returned_preview["ok"], returned_preview
        assert_same_quantized_audio(pcm(returned_preview["output_path"]), pcm(joint_preview["output_path"]))
        records.append({"test": "segmented_published_unrecorded_restart_recovery_and_pinned_project_return",
                        "status": "pass", "published_sha256_preserved": published_hash})
        if app:
            qt = Client(app, root, "qt", source=source)
            clients.append(qt)
            assert qt.ready["ok"], qt.ready
            qt_base = qt.ready["snapshot"]["base"]
            qt_transport = transport(qt, qt_base)
            qt_plan = qt.send(dict(parameters, command="validate", base=qt_base))
            qt_preview = qt.send(dict(parameters, command="preview", base=qt_base))
            assert qt_plan["ok"] and qt_preview["ok"], (qt_plan, qt_preview)
            assert qt_preview["proposed_graph_hash_blake3"] == plan["proposed_graph_hash_blake3"]
            qt_lsb = assert_same_quantized_audio(pcm(qt_preview["output_path"]), pcm(preview["output_path"]))
            assert_source_projection(original["output_path"], qt_preview["output_path"])
            qt_saved = qt.send(dict(request, base=qt_base))
            assert qt_saved["ok"], qt_saved
            qt_joint = dict(joint, base=qt_saved["base"])
            qt_joint_preview = qt.send(dict(qt_joint, command="preview"))
            assert qt_joint_preview["ok"], qt_joint_preview
            assert_same_quantized_audio(pcm(qt_joint_preview["output_path"]), pcm(joint_preview["output_path"]))
            qt_second = qt.send(dict(qt_joint, command="apply", request_key="joint",
                                      expected_graph_hash_blake3=joint_plan["proposed_graph_hash_blake3"]))
            assert qt_second["ok"], qt_second
            qt_session = Path(qt.ready["snapshot"]["session_root"])
            qt.close()
            cross = client("qt-to-cli", resume=qt_session)
            assert cross.ready["snapshot"]["base"] == qt_second["base"]
            assert cross.ready["snapshot"]["edit_context"]["current_controls"]["segments"] == replacement
            cross_preview = cross.send({"command": "preview", "base": qt_second["base"], "gain_centibels": 0})
            assert cross_preview["ok"], cross_preview
            assert_same_quantized_audio(pcm(cross_preview["output_path"]), pcm(joint_preview["output_path"]))
            records.append({"test": "actual_qt_proposed_segments_joint_trim_and_cli_resume_parity", "status": "pass",
                            "qt_cli_max_pcm24_lsb": qt_lsb, **qt_transport})
        assert sha(source) == source_hash and sha(original_owned) == original_hash
        report.update(status="pass", original_unchanged=True)
    except BaseException as error:
        report.update(status="fail", error=repr(error))
        raise
    finally:
        for index, value in enumerate(clients):
            (root / f"transcript-{index}.json").write_text(json.dumps(value.transcript, indent=2))
            if value.proc.poll() is None:
                value.close()
        (root / "report.json").write_text(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
