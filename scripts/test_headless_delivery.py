#!/usr/bin/env python3
"""Real delivery profiles over the existing saved-state/native CPU owners.
Only 3-second synthetic audio, private catalogs, and bounded functional decodes.
No inference, devices, global GUI or benchmark. Direct SQLite writes only inject
one failure trigger in this test's own catalog; edits use the production service.
"""
import argparse
import array
import copy
import json
import math
import os
from pathlib import Path
import platform
import shutil
import sqlite3
import subprocess
from test_headless_editor import CliClient
from test_editor_stdio import Client, pcm, sha
from test_headless_tone import fixture


def decoded(path, rate, channels):
    result = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0",
                             "-f", "f32le", "-acodec", "pcm_f32le", "-ar", str(rate),
                             "-ac", str(channels), "-"], capture_output=True, check=True, timeout=20)
    samples = array.array("f")
    samples.frombytes(result.stdout)
    assert len(samples) % channels == 0 and samples
    assert all(math.isfinite(value) for value in samples)
    return samples


def tone_ratio(samples, rate, channels):
    # Two coherent seconds, excluding filter startup and the authored fades.
    selected = samples[rate // 2 * channels:rate * 5 // 2 * channels:channels]
    assert len(selected) == rate * 2
    amplitudes = []
    for frequency in [200, 1000]:
        sine = sum(value * math.sin(2 * math.pi * frequency * index / rate)
                   for index, value in enumerate(selected))
        cosine = sum(value * math.cos(2 * math.pi * frequency * index / rate)
                     for index, value in enumerate(selected))
        amplitudes.append(math.hypot(sine, cosine))
    return 20 * math.log10(amplitudes[1] / amplitudes[0])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--desktop-app", type=Path)
    parser.add_argument("--mode", choices=["cli", "interop", "all"], default="all")
    args = parser.parse_args()
    if args.mode == "interop" and not args.desktop_app:
        parser.error("--mode interop requires --desktop-app")
    for command in ["ffmpeg", "ffprobe"]:
        if not shutil.which(command):
            parser.error(f"{command} is required for independent candidate checks")
    cli, root = args.cli.resolve(strict=True), args.output.resolve()
    app = args.desktop_app.resolve(strict=True) if args.desktop_app else None
    root.mkdir(parents=True, exist_ok=False)
    clients, records = [], []
    report = {"binary": str(cli), "binary_sha256": sha(cli), "platform": platform.platform(),
              "desktop_binary": str(app) if app else None, "desktop_sha256": sha(app) if app else None,
              "tests": records, "inference_jobs": 0, "benchmark": False,
              "sample": "3s 44100Hz mono five-tone PCM16; trim 200..2800ms; lowcut80Hz, bell1kHz -6dB"}

    def rejected(value, code=None):
        assert value["ok"] is False, value
        if code:
            assert value["error"]["code"] == code, value

    def client(label, **kwargs):
        value = CliClient(cli, root, label, **kwargs)
        clients.append(value)
        return value

    def save(value):
        snapshot = value.ready["snapshot"]
        equalizer = copy.deepcopy(snapshot["edit_context"]["current_controls"]["equalizer"])
        equalizer["bands"][2]["gain_centibels"] = -600
        params = {"base": snapshot["base"], "gain_centibels": -100, "low_cut_hertz": 80,
                  "equalizer": equalizer, "trim": {"start_millis": 200, "end_millis": 2800},
                  "fades": {"in_millis": 30, "out_millis": 50}}
        proposed = value.send(dict(command="preview", **params))
        assert proposed["ok"], proposed
        request = dict(command="apply", request_key="tone", **params,
                       expected_graph_hash_blake3=proposed["proposed_graph_hash_blake3"])
        receipt = value.send(request)
        assert receipt["ok"], receipt
        return receipt, proposed, request

    def export(value, base, label, profile=None):
        extension = next(row["extension"] for row in formats if row["format"] == profile["format"]) if profile else "wav"
        request = {"command": "export", "request_key": label, "base": base,
                   "destination": str(root / f"{label}.{extension}")}
        if profile is not None:
            request["profile"] = profile
        receipt = value.send(request)
        assert receipt["ok"], receipt
        assert value.send(request) == receipt
        return receipt, request

    def verify(receipt):
        path, profile, evidence = Path(receipt["output_path"]), receipt["profile"], receipt["audio"]
        row = next(row for row in formats if row["format"] == profile["format"])
        probe = json.loads(subprocess.run([str(cli), "probe", str(path), "--json"],
                          capture_output=True, text=True, check=True, timeout=15).stdout)
        assert probe["codec_name"] == row["codec"] and probe["bit_depth"] == row["bit_depth"], probe
        assert probe["sample_rate_hz"] == evidence["sample_rate"] == profile["sample_rate"]
        assert probe["channels"] == evidence["channel_count"] == profile["channels"]
        assert evidence["bit_depth"] == row["bit_depth"] and path.stat().st_size == evidence["size_bytes"]
        # A second implementation inspects the actual codec/precision and container tag.
        independent = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_streams",
                                  "-show_format", "-of", "json", str(path)], capture_output=True,
                                  text=True, check=True, timeout=15).stdout)
        stream = independent["streams"][0]
        assert stream["codec_name"] == row["codec"] and int(stream["sample_rate"]) == profile["sample_rate"]
        assert stream["channels"] == profile["channels"]
        if row["bit_depth"]:
            assert int(stream.get("bits_per_raw_sample", 0) or stream.get("bits_per_sample", 0)) == row["bit_depth"], stream
        tags = independent["format"].get("tags", {})
        assert tags.get("comment") == evidence["source_disclosure_comment"], tags
        samples = decoded(path, profile["sample_rate"], profile["channels"])
        expected = round(2.6 * profile["sample_rate"])
        tolerance = 4 * 1152 if profile["format"] in ["mp3", "aac_m4a"] else 2
        assert abs(len(samples) // profile["channels"] - expected) <= tolerance
        assert evidence["frame_count"] == expected
        ratio = tone_ratio(samples, profile["sample_rate"], profile["channels"])
        assert -7.0 < ratio < -5.0, (profile, ratio)
        return {"profile": profile, "codec": stream["codec_name"], "bit_depth": row["bit_depth"],
                "delivery_pcm_frames": evidence["frame_count"], "decoded_frames": len(samples) // profile["channels"],
                "container_duration_millis": probe["duration_ms"], "tone_1k_to_200_decibels": ratio,
                "file_sha256": sha(path)}

    try:
        discovery = json.loads(subprocess.run([str(cli), "capabilities"], check=True,
                               capture_output=True, text=True, timeout=15).stdout)
        formats = discovery["headless_editor"]["delivery"]["formats"]
        assert len(formats) == 6 and all(type(row["encoder_available"]) is bool for row in formats)
        assert discovery["infer"]["state"] == "not_probed" and list(root.iterdir()) == []
        (root / "capabilities.json").write_text(json.dumps(discovery, indent=2))
        source = root / "合成 delivery # original.wav"
        fixture(source)
        source_hash = sha(source)
        report.update(input_sha256=source_hash, input_sample_rate=44100, input_frames=132300)
        first = client("delivery", source=source)
        assert first.ready["ok"], first.ready
        initial = first.ready["snapshot"]
        session = Path(initial["session_root"])
        assert first.send({"command": "capabilities"}) == discovery["headless_editor"]
        if args.mode != "interop":
            before = sha(session / "catalog.sqlite")
            invalid = [{"format": "unknown"}, {"format": "mp3", "sample_rate": 96000},
                       {"format": "wav_pcm24", "sample_rate": 48000.0}, {"format": "flac24", "channels": 3},
                       {"format": "mp3", "bitrate_kbps": 127}, {"format": "wav_pcm16", "bitrate_kbps": 192},
                       {"format": "flac24", "bit_depth": 16}, {"format": "aac_m4a", "extra": True}]
            for profile in invalid:
                rejected(first.send({"command": "export", "request_key": "invalid", "base": initial["base"],
                         "destination": str(root / "invalid.wav"), "profile": profile}))
            request = {"command": "export", "request_key": "invalid", "base": initial["base"],
                       "destination": str(root / "invalid.mp3"), "profile": {"format": "mp3", "channels": 2}}
            raw = json.dumps(request, separators=(",", ":")).replace('"channels":2', '"channels":2,"channels":1')
            rejected(first.raw(raw.encode()))
            rejected(first.send({"command": "preview", "base": initial["base"], "gain_centibels": 0,
                                 "profile": {"format": "mp3"}}))
            assert sha(session / "catalog.sqlite") == before and not (root / "invalid.wav").exists()
            records.append({"test": "side_effect_free_native_encoder_discovery_and_strict_atomic_profile_schema", "status": "pass"})
        saved, preview, apply_request = save(first)
        session_base = saved["base"]
        legacy, legacy_request = export(first, session_base, "legacy-default")
        assert legacy["profile"] == {"format": "wav_pcm24", "sample_rate": 48000, "channels": 2}
        assert pcm(legacy["output_path"]) == pcm(preview["output_path"])
        first.close()
        active = client("resumed", resume=session)
        assert active.ready["ok"] and active.send(apply_request) == saved
        assert active.send(legacy_request) == legacy
        rejected(active.send(dict(legacy_request, request_key="stale", base=initial["base"])), "base_conflict")
        if args.mode != "interop":
            records.append({"test": "fixed_preview_and_legacy_export_receipts_restart_cas", "status": "pass"})
            exports, last_request, last_receipt = [], None, None
            for row in formats:
                if not row["encoder_available"]:
                    request = {"command": "export", "request_key": "missing-" + row["format"], "base": session_base,
                               "destination": str(root / ("missing." + row["extension"])), "profile": {"format": row["format"]}}
                    rejected(active.send(request), "encoder_unavailable")
                    assert not Path(request["destination"]).exists()
                    exports.append({"profile": row["format"], "status": "encoder_unavailable"})
                    continue
                for rate in row["sample_rates"]:
                    bitrates = row["bitrate_kbps"] or [None]
                    for bitrate in bitrates:
                        profile = {"format": row["format"], "sample_rate": rate, "channels": 2 if rate == 48000 else 1}
                        if bitrate is not None:
                            profile["bitrate_kbps"] = bitrate
                        label = f"{row['format']}-{rate}-{bitrate or 'lossless'}"
                        receipt, request = export(active, session_base, label, profile)
                        exports.append(dict(verify(receipt), status="pass"))
                        last_request, last_receipt = request, receipt
            assert active.send({"command": "snapshot"})["base"] == session_base
            records.append({"test": "real_formats_rates_channels_all_lossy_bitrates_precision_tags_and_tone", "status": "pass", "exports": exports})
            if last_request:
                active.close()
                active = client("profile-reopen", resume=session)
                assert active.ready["ok"] and active.send(last_request) == last_receipt
                drift = copy.deepcopy(last_request)
                drift["profile"]["channels"] = 1 if drift["profile"]["channels"] == 2 else 2
                rejected(active.send(drift), "request_key_conflict")
            wrong = dict(legacy_request, request_key="extension", profile={"format": "flac24"})
            rejected(active.send(wrong))
            owned = next((session / "media").glob("*/*.wav"))
            owned_hash = sha(owned)
            symlink, hardlink = root / "original-symlink.flac", root / "original-hardlink.flac"
            symlink.symlink_to(owned)
            os.link(owned, hardlink)
            for index, destination in enumerate([owned, source, symlink, hardlink, Path(legacy["output_path"])]):
                profile = {"format": "flac24"} if destination.suffix == ".flac" else None
                request = dict(legacy_request, request_key=f"guard-{index}", destination=str(destination))
                if profile:
                    request["profile"] = profile
                rejected(active.send(request))
            assert sha(owned) == owned_hash and sha(source) == source_hash
            records.append({"test": "profile_bound_idempotency_extension_and_original_alias_no_clobber", "status": "pass"})
            for row in formats:
                if row["encoder_available"]:
                    destination = root / ("cancel-" + row["format"] + "." + row["extension"])
                    siblings = sorted(str(path) for path in root.glob(".echo-tool-*"))
                    request = {"command": "export", "request_key": "cancel-" + row["format"], "base": session_base,
                               "destination": str(destination), "profile": {"format": row["format"]}, "timeout_ms": 1}
                    rejected(active.send(request), "render_cancelled")
                    assert not destination.exists() and siblings == sorted(str(path) for path in root.glob(".echo-tool-*"))
                    assert active.send({"command": "snapshot"})["base"] == session_base
            records.append({"test": "all_available_formats_cancel_before_publication_candidate_cleanup", "status": "pass"})
            available = next(row for row in sorted(formats, key=lambda row: row["format"] != "flac24") if row["encoder_available"])
            with sqlite3.connect(session / "catalog.sqlite") as database:
                database.execute("CREATE TRIGGER fail_delivery_export BEFORE INSERT ON render_exports BEGIN SELECT RAISE(ABORT,'synthetic delivery failure'); END")
            recovery = {"command": "export", "request_key": "recover-profile", "base": session_base,
                        "destination": str(root / ("recover." + available["extension"])),
                        "profile": {"format": available["format"], "sample_rate": 44100, "channels": 1}}
            partial = active.send(recovery)
            rejected(partial, "pending_export")
            assert partial["retain_candidate"] and partial["status"] == "published_unrecorded", partial
            candidate, published = Path(partial["candidate_path"]), Path(partial["output_path"])
            assert os.path.samefile(candidate, published)
            published_hash = sha(published)
            rejected(active.send({"command": "apply", "request_key": "blocked", "base": session_base, "gain_centibels": 0}), "pending_export")
            active.close()
            with sqlite3.connect(session / "catalog.sqlite") as database:
                database.execute("DROP TRIGGER fail_delivery_export")
            active = client("recovery", resume=session)
            receipt = active.send(recovery)
            assert receipt["ok"] and active.send(recovery) == receipt
            assert sha(published) == published_hash and not candidate.exists()
            verify(receipt)
            records.append({"test": "noncanonical_profile_retained_publication_restart_atomic_recovery", "status": "pass"})
            handoff = active.send({"command": "handoff", "request_key": "handoff", "base": session_base,
                                   "destination": str(root / "delivery.echo")})
            assert handoff["ok"], handoff
            returned = client("project-return", project=Path(handoff["output_path"]), project_hash=handoff["output_hash_blake3"])
            assert returned.ready["ok"], returned.ready
            assert returned.ready["snapshot"]["base"]["graph_hash_blake3"] == session_base["graph_hash_blake3"]
            receipt, _ = export(returned, returned.ready["snapshot"]["base"], "return-default")
            assert pcm(receipt["output_path"]) == pcm(legacy["output_path"])
            returned.close()
            records.append({"test": "delivery_profiles_do_not_change_saved_graph_or_project_handoff", "status": "pass"})
        if app and args.mode != "cli":
            qt = Client(app, root, "qt-delivery", source=source)
            clients.append(qt)
            assert qt.ready["ok"], qt.ready
            contender = client("locked-qt", resume=Path(qt.ready["snapshot"]["session_root"]))
            rejected(contender.ready)
            assert contender.proc.wait(timeout=10) != 0
            qt_saved, qt_preview, _ = save(qt)
            assert qt_preview["proposed_graph_hash_blake3"] == preview["proposed_graph_hash_blake3"]
            assert pcm(qt_preview["output_path"]) == pcm(preview["output_path"])
            comparisons, qt_receipts = [], []
            for index, row in enumerate(formats):
                if not row["encoder_available"]:
                    continue
                profile = {"format": row["format"], "sample_rate": 44100 if index % 2 else 48000,
                           "channels": 1 if index % 2 else 2}
                if row["bitrate_kbps"]:
                    profile["bitrate_kbps"] = 256
                left, _ = export(active, session_base, "cli-parity-" + row["format"], profile)
                right, qt_request = export(qt, qt_saved["base"], "qt-parity-" + row["format"], profile)
                qt_receipts.append((qt_request, right))
                verify(left)
                verify(right)
                a, b = [decoded(value["output_path"], profile["sample_rate"], profile["channels"]) for value in [left, right]]
                assert len(a) == len(b)
                maximum = max(abs(x-y) for x, y in zip(a, b))
                # The existing exporter uses triangular dither for PCM16/24,
                # including FLAC24. Follow the existing composition consumer's
                # three-LSB bound for two independently quantized renders.
                precision = row["bit_depth"]
                maximum_lsb = maximum * (2 ** (precision - 1)) if precision in [16, 24] else None
                if maximum_lsb is not None:
                    assert maximum_lsb <= 3, (profile, maximum_lsb)
                else:
                    assert maximum <= 1e-7, (profile, maximum)
                comparisons.append({"profile": profile, "max_decoded_sample_error": maximum,
                                    "max_quantized_lsb": maximum_lsb,
                                    "quantization_tolerance_lsb": 3 if maximum_lsb is not None else None,
                                    "frames": len(a) // profile["channels"]})
            qt.close()
            qt_reopened = Client(app, root, "qt-reopened", resume=Path(qt.ready["snapshot"]["session_root"]))
            clients.append(qt_reopened)
            assert qt_reopened.ready["ok"], qt_reopened.ready
            for request, receipt in qt_receipts:
                assert qt_reopened.send(request) == receipt
            qt_reopened.close()
            records.append({"test": "actual_qt_and_cli_saved_native_delivery_parity_restart_receipts_and_session_lock", "status": "pass", "comparisons": comparisons})
        active.close()
        report.update(status="pass", original_unchanged=sha(source) == source_hash)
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
