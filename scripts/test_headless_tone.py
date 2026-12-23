#!/usr/bin/env python3
"""Real low-cut/EQ edit, restart and export contracts using synthetic audio only.
No inference, devices, GUI windows or performance load. SQLite is used solely to
inject a publication failure in the fixture's own catalog, never to author edits.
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
from test_headless_editor import CliClient
from test_editor_stdio import Client, pcm, sha
from test_editor_stdio_composition import assert_same_quantized_audio


def fixture(path):
    frequencies = [20, 200, 1000, 3000, 10000]
    with wave.open(str(path), "wb") as out:
        out.setparams((1, 2, 44100, 0, "NONE", "not compressed"))
        out.writeframes(b"".join(struct.pack("<h", round(sum(
            1500 * math.sin(2 * math.pi * frequency * index / 44100)
            for frequency in frequencies))) for index in range(3 * 44100)))
    return frequencies


def amplitudes(path, frequencies):
    data = pcm(path)
    # Coherent two-second Fourier projection after filter startup settles.
    samples = [int.from_bytes(data[index:index+3], "little", signed=True)
               for index in range(24000 * 6, 120000 * 6, 6)]
    assert len(samples) == 96000
    result = {}
    for frequency in frequencies:
        sine = sum(value * math.sin(2 * math.pi * frequency * index / 48000)
                   for index, value in enumerate(samples))
        cosine = sum(value * math.cos(2 * math.pi * frequency * index / 48000)
                     for index, value in enumerate(samples))
        result[frequency] = 2 * math.hypot(sine, cosine) / len(samples)
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--desktop-app", type=Path)
    args = parser.parse_args()
    cli, root = args.cli.resolve(strict=True), args.output.resolve()
    app = args.desktop_app.resolve(strict=True) if args.desktop_app else None
    root.mkdir(parents=True, exist_ok=False)
    records, clients = [], []
    report = {"binary": str(cli), "binary_sha256": sha(cli), "platform": platform.platform(),
              "desktop_binary": str(app) if app else None, "desktop_sha256": sha(app) if app else None,
              "input_sample_rate": 44100, "input_frames": 132300, "inference_jobs": 0,
              "benchmark": False, "tests": records}

    def rejected(value, code=None):
        assert value["ok"] is False, value
        if code:
            assert value["error"]["code"] == code, value

    def client(label, **kwargs):
        value = CliClient(cli, root, label, **kwargs)
        clients.append(value)
        return value

    try:
        discovery = json.loads(subprocess.run([str(cli), "capabilities"], check=True,
                               capture_output=True, text=True, timeout=15).stdout)
        assert discovery["coverage"]["native_low_cut_six_band_equalizer"] == "available"
        assert discovery["infer"]["state"] == "not_probed" and list(root.iterdir()) == []
        (root / "capabilities.json").write_text(json.dumps(discovery, indent=2))
        source = root / "合成 tone # original.wav"
        frequencies = fixture(source)
        source_hash = sha(source)
        report["input_sha256"] = source_hash
        first = client("tone", source=source)
        assert first.ready["ok"], first.ready
        snapshot = first.ready["snapshot"]
        base, session = snapshot["base"], Path(snapshot["session_root"])
        assert first.send({"command": "capabilities"}) == discovery["headless_editor"]
        equalizer = snapshot["edit_context"]["current_controls"]["equalizer"]
        parameters = {"base": base, "gain_centibels": 0, "low_cut_hertz": 80,
                      "equalizer": copy.deepcopy(equalizer)}
        bad_values = [dict(parameters, low_cut_hertz=value) for value in [-1, 19, 241, 80.5]]
        for field, value in [("filter_kind", "unknown"), ("frequency_hertz", 0),
                             ("frequency_hertz", 20001), ("q_hundredths", 9),
                             ("q_hundredths", 2001), ("gain_centibels", -1201), ("extra", 1)]:
            bad = copy.deepcopy(parameters)
            bad["equalizer"]["enabled"] = False
            bad["equalizer"]["bands"][0][field] = value
            bad_values.append(bad)
        for count in [0, 5, 7]:
            bad = copy.deepcopy(parameters)
            bad["equalizer"]["bands"] = (bad["equalizer"]["bands"] * 2)[:count]
            bad_values.append(bad)
        before_catalog = sha(session / "catalog.sqlite")
        for value in bad_values:
            rejected(first.send(dict(command="apply", request_key="invalid", **value)))
        duplicate = json.dumps(dict(command="validate", **parameters), separators=(",", ":"))
        duplicate = duplicate.replace('"enabled":true', '"enabled":true,"enabled":false', 1)
        rejected(first.raw(duplicate.encode()))
        assert sha(session / "catalog.sqlite") == before_catalog
        assert first.send({"command": "snapshot"})["base"] == base
        records.append({"test": "strict_tone_schema_invalid_disabled_parameters_and_atomic_recovery", "status": "pass"})

        original = first.send({"command": "preview", "base": base, "gain_centibels": 0})
        assert original["ok"], original
        reference = amplitudes(original["output_path"], frequencies)
        low = first.send({"command": "preview", "base": base, "gain_centibels": 0, "low_cut_hertz": 80})
        assert low["ok"], low
        measured = amplitudes(low["output_path"], frequencies)
        low_db = {frequency: 20 * math.log10(measured[frequency] / reference[frequency]) for frequency in frequencies}
        assert -25 < low_db[20] < -23 and abs(low_db[1000]) < 0.1, low_db
        responses = {}
        for kind, band_index, frequency, target_frequency, gain, limits in [
            ("bell", 2, 1000, 1000, -600, (-6.2, -5.8)),
            ("low_shelf", 0, 200, 20, 600, (5.5, 6.3)),
            ("high_shelf", 5, 3000, 10000, -600, (-6.3, -5.5)),
            ("notch", 3, 3000, 3000, 0, (-150, -35)),
        ]:
            eq = copy.deepcopy(equalizer)
            eq["bands"][band_index].update(enabled=True, filter_kind=kind,
                frequency_hertz=frequency, q_hundredths=100, gain_centibels=gain)
            preview = first.send({"command": "preview", "base": base, "gain_centibels": 0, "equalizer": eq})
            assert preview["ok"], preview
            actual = amplitudes(preview["output_path"], frequencies)
            db = 20 * math.log10(actual[target_frequency] / reference[target_frequency])
            assert limits[0] < db < limits[1], (kind, db)
            responses[kind] = {"measured_decibels": db, "frequency_hertz": target_frequency}
        records.append({"test": "real_engine_low_cut_and_all_four_equalizer_shapes", "status": "pass",
                        "low_cut_attenuation_decibels": low_db, "equalizer_responses": responses,
                        "measurement": "five-tone PCM16 source; coherent 2s projection after 0.5s settling"})

        eq = copy.deepcopy(equalizer)
        eq["bands"][0].update(frequency_hertz=200, gain_centibels=-300)
        eq["bands"][2]["gain_centibels"] = -600
        eq["bands"][3].update(enabled=True, filter_kind="notch", frequency_hertz=3000, q_hundredths=200)
        eq["bands"][5].update(frequency_hertz=4000, gain_centibels=-300)
        disabled = dict(eq, enabled=False)
        bypass = first.send({"command": "preview", "base": base, "gain_centibels": 0, "low_cut_hertz": 0, "equalizer": disabled})
        assert bypass["ok"], bypass
        bypass_lsb = assert_same_quantized_audio(pcm(bypass["output_path"]), pcm(original["output_path"]))
        parameters.update(gain_centibels=-100, equalizer=eq,
                          trim={"start_millis": 200, "end_millis": 2800},
                          fades={"in_millis": 30, "out_millis": 50})
        plan = first.send(dict(command="validate", **parameters))
        preview = first.send(dict(command="preview", **parameters))
        assert plan["ok"] and preview["ok"], (plan, preview)
        assert plan["proposed_graph_hash_blake3"] == preview["proposed_graph_hash_blake3"]
        assert sha(session / "catalog.sqlite") == before_catalog
        cache_before = sorted(str(p) for p in (session / "cache/tool-previews").iterdir())
        rejected(first.send(dict(command="preview", timeout_ms=1, **parameters)), "render_cancelled")
        assert sorted(str(p) for p in (session / "cache/tool-previews").iterdir()) == cache_before
        request = dict(command="apply", request_key="tone", expected_graph_hash_blake3=plan["proposed_graph_hash_blake3"], **parameters)
        rejected(first.send(dict(request, low_cut_hertz=100)), "reviewed_graph_conflict")
        saved = first.send(request)
        assert saved["ok"] and first.send(request) == saved, saved
        rejected(first.send(dict(request, low_cut_hertz=100)), "request_key_conflict")
        rejected(first.send(dict(request, request_key="stale")), "base_conflict")
        preserved = first.send({"command": "validate", "base": saved["base"], "gain_centibels": -100})
        assert preserved["controls"]["equalizer"] == eq and preserved["controls"]["low_cut_hertz"] == 80
        first.close()
        records.append({"test": "reviewed_tone_trim_fades_bypass_deadline_cleanup_cas_and_omission", "status": "pass", "bypass_max_lsb": bypass_lsb})

        reopened = client("reopened", resume=session)
        assert reopened.ready["snapshot"]["base"] == saved["base"]
        assert reopened.send(request) == saved
        export = {"command": "export", "request_key": "delivery", "base": saved["base"], "destination": str(root / "tone-export.wav")}
        delivered = reopened.send(export)
        assert delivered["ok"] and reopened.send(export) == delivered, delivered
        export_lsb = assert_same_quantized_audio(pcm(preview["output_path"]), pcm(delivered["output_path"]))
        owned = next((session / "media").glob("*/*.wav"))
        original_hash = sha(owned)
        symlink, hardlink = root / "symlink.wav", root / "hardlink.wav"
        symlink.symlink_to(owned)
        os.link(owned, hardlink)
        for index, destination in enumerate([owned, symlink, hardlink, source, Path(delivered["output_path"])]):
            rejected(reopened.send(dict(export, request_key=f"guard-{index}", destination=str(destination))))
        assert sha(owned) == original_hash and sha(source) == source_hash
        handoff = reopened.send({"command": "handoff", "request_key": "handoff", "base": saved["base"], "destination": str(root / "tone.echo")})
        assert handoff["ok"], handoff
        records.append({"test": "tone_persist_restart_export_replay_and_original_alias_protection", "status": "pass", "preview_export_max_lsb": export_lsb})

        with sqlite3.connect(session / "catalog.sqlite") as database:
            database.execute("CREATE TRIGGER fail_tone_export BEFORE INSERT ON render_exports BEGIN SELECT RAISE(ABORT,'synthetic tone export failure'); END")
        recovery_request = dict(export, request_key="recover", destination=str(root / "recovered.wav"))
        partial = reopened.send(recovery_request)
        rejected(partial, "pending_export")
        assert partial["retain_candidate"] and partial["status"] == "published_unrecorded", partial
        candidate, published = Path(partial["candidate_path"]), Path(partial["output_path"])
        assert os.path.samefile(candidate, published)
        published_hash = sha(published)
        rejected(reopened.send({"command": "apply", "request_key": "blocked", "base": saved["base"], "gain_centibels": 0}), "pending_export")
        reopened.close()
        with sqlite3.connect(session / "catalog.sqlite") as database:
            database.execute("DROP TRIGGER fail_tone_export")
        recovered = client("recovered", resume=session)
        receipt = recovered.send(recovery_request)
        assert receipt["ok"] and recovered.send(recovery_request) == receipt, receipt
        assert sha(published) == published_hash and not candidate.exists()
        recovered.close()
        records.append({"test": "tone_publication_failure_retention_restart_recovery", "status": "pass"})

        returned = client("project-return", project=Path(handoff["output_path"]), project_hash=handoff["output_hash_blake3"])
        assert returned.ready["ok"], returned.ready
        controls = returned.ready["snapshot"]["edit_context"]["current_controls"]
        assert controls["equalizer"] == eq and controls["low_cut_hertz"] == 80
        result = returned.send({"command": "export", "request_key": "returned", "base": returned.ready["snapshot"]["base"], "destination": str(root / "returned.wav")})
        assert result["ok"], result
        project_lsb = assert_same_quantized_audio(pcm(result["output_path"]), pcm(delivered["output_path"]))
        returned.close()
        records.append({"test": "saved_project_return_preserves_tone_graph_and_native_audio", "status": "pass", "max_lsb": project_lsb})
        if app:
            qt = Client(app, root, "qt-tone", source=source)
            clients.append(qt)
            assert qt.ready["ok"], qt.ready
            actual = qt.send(dict(command="preview", **dict(parameters, base=qt.ready["snapshot"]["base"])))
            assert actual["ok"], actual
            assert actual["proposed_graph_hash_blake3"] == preview["proposed_graph_hash_blake3"]
            maximum = assert_same_quantized_audio(pcm(actual["output_path"]), pcm(preview["output_path"]))
            qt.close()
            records.append({"test": "updated_qt_stdio_cli_native_tone_projection_pcm_parity", "status": "pass", "max_lsb": maximum})
        report.update(original_unchanged=sha(source) == source_hash, receipt=delivered, status="pass")
    except Exception as error:
        report.update(status="fail", error=str(error))
        raise
    finally:
        for index, value in enumerate(clients):
            (root / f"transcript-{index}.json").write_text(json.dumps(value.transcript, indent=2))
            if value.proc.poll() is None:
                value.proc.kill()
                value.proc.wait()
            value.selector.close()
            value.log.close()
        (root / "report.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
