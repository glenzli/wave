#!/usr/bin/env python3
"""Native trim/fade/gain closure, cancellation, conflict and old-receipt compatibility.
No GUI, inference or performance benchmark. Every audio/catalog fixture is synthetic.
"""
import argparse
import json
import math
import shutil
import struct
import wave
from pathlib import Path
from test_editor_stdio import Client, pcm, rms, sha


def fixture(path):
    with wave.open(str(path), "wb") as out:
        out.setparams((1, 2, 44100, 0, "NONE", "not compressed"))
        # Time-varying amplitude distinguishes absolute source coordinates from
        # relative-to-the-current-trim coordinates, even for a periodic tone.
        out.writeframes(b"".join(struct.pack("<h", round((1500 + 800 * n / 44100) * math.sin(2 * math.pi * 440 * n / 44100))) for n in range(5 * 44100)))


def samples(data):
    return [int.from_bytes(data[i:i+3], "little", signed=True) for i in range(0, len(data), 3)]


def assert_envelope(original, actual, start_ms, end_ms, fade_in_ms, fade_out_ms, gain):
    expected = samples(original)[start_ms * 48 * 2:end_ms * 48 * 2]
    observed = samples(actual)
    assert len(expected) == len(observed)
    frames = len(expected) // 2
    factors = [min(1, frame / (fade_in_ms * 48)) if fade_in_ms else 1 for frame in range(frames)]
    if fade_out_ms:
        factors = [min(value, (frames - frame) / (fade_out_ms * 48)) for frame, value in enumerate(factors)]
    target = [value * 10 ** (gain / 2000) * factors[index // 2] for index, value in enumerate(expected)]
    residual = math.sqrt(sum((a - b) ** 2 for a, b in zip(observed, target)) / max(1, sum(v * v for v in target)))
    assert residual < 0.0001, residual
    return residual


def assert_same_quantized_audio(first, second):
    a, b = samples(first), samples(second)
    assert len(a) == len(b)
    # Production PCM24 delivery uses triangular dither. Independent renders may
    # differ by quantization noise; two +/-1-LSB dither terms plus rounding have
    # a 3-LSB pairwise bound. Do not confuse a new render with receipt replay.
    maximum = max(abs(x-y) for x,y in zip(a,b))
    assert maximum <= 3, maximum
    return maximum


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--legacy-session", type=Path)
    parser.add_argument("--legacy-transcript", type=Path)
    args = parser.parse_args()
    assert bool(args.legacy_session) == bool(args.legacy_transcript)
    root = args.output.resolve()
    root.mkdir(parents=True, exist_ok=False)
    app = args.app.resolve(strict=True)
    source = root / "time-varying-44100.wav"
    fixture(source)
    original_hash = sha(source)
    clients = []
    report = {"binary": str(app), "binary_sha256": sha(app), "tests": [], "benchmark": False}
    try:
        client = Client(app, root, "composed", source=source)
        clients.append(client)
        assert client.ready["ok"], client.ready
        initial = client.ready["snapshot"]
        base = initial["base"]
        session = Path(initial["session_root"])
        original = client.send({"command":"preview","base":base,"gain_centibels":0})
        assert original["ok"], original
        edit = {"base":base,"gain_centibels":-600,"trim":{"start_millis":600,"end_millis":3400},"fades":{"in_millis":250,"out_millis":400}}
        preview = client.send(dict(edit, command="preview"))
        assert preview["ok"] and preview["audio"]["frame_count"] == 134400, preview
        residual = assert_envelope(pcm(original["output_path"]), pcm(preview["output_path"]), 600, 3400, 250, 400, -600)
        assert client.send({"command":"snapshot"})["base"] == base
        apply = dict(edit, command="apply", request_key="composed")
        saved = client.send(apply)
        assert saved["ok"], saved
        export = {"command":"export","request_key":"delivery","base":saved["base"],"destination":str(root / "delivery.wav")}
        delivery = client.send(export)
        assert delivery["ok"], delivery
        maximum_lsb = assert_same_quantized_audio(pcm(delivery["output_path"]), pcm(preview["output_path"]))
        export_residual = assert_envelope(pcm(original["output_path"]), pcm(delivery["output_path"]), 600,3400,250,400,-600)
        report["tests"].append({"test":"native_absolute_trim_gain_and_both_fades_preview_apply_export","status":"pass","frames":134400,"relative_pcm_residual":residual,"export_relative_pcm_residual":export_residual,"preview_export_max_lsb":maximum_lsb,"pcm24_quantization_tolerance_lsb":3})
        for bad in [dict(edit, trim={"start_millis":600,"end_millis":600}), dict(edit, trim={"start_millis":0,"end_millis":5001}), dict(edit, trim={"start_millis":0,"end_millis":100}), dict(edit, fades={"in_millis":2800,"out_millis":1}), dict(edit, trim={"start_millis":0,"end_millis":1000,"extra":1})]:
            rejected = client.send(dict(bad, command="apply", request_key="invalid", base=saved["base"]))
            assert not rejected["ok"], rejected
            assert client.send({"command":"snapshot"})["base"] == saved["base"]
        conflict = client.send(dict(apply, request_key="stale"))
        assert conflict["error"]["code"] == "base_conflict" and conflict["current_base"] == saved["base"], conflict
        assert client.send(dict(apply, gain_centibels=-601))["error"]["code"] == "request_key_conflict"
        assert client.send(apply) == saved
        report["tests"].append({"test":"invalid_compositions_atomic_and_conflict_returns_current_base","status":"pass"})
        cancelled = client.send({"command":"preview","base":saved["base"],"gain_centibels":-600,"trim":{"start_millis":0,"end_millis":5000},"timeout_ms":1})
        assert not cancelled["ok"] and cancelled["error"]["code"] in ("render_cancelled","render_rejected"), cancelled
        assert client.send({"command":"snapshot"})["base"] == saved["base"]
        assert not list((session / "cache/tool-previews").glob(".echo-tool-*"))
        client.close()
        resumed = Client(app, root, "resumed", resume=session)
        clients.append(resumed)
        assert resumed.ready["snapshot"]["base"] == saved["base"]
        assert resumed.send(apply) == saved and resumed.send(export) == delivery
        # Omitting trim retains source 600..3400; a short trim + fades together
        # is one valid edit even though changing only the trim would be invalid.
        fades = resumed.send({"command":"preview","base":saved["base"],"gain_centibels":-300,"fades":{"in_millis":50,"out_millis":50}})
        assert fades["ok"] and fades["audio"]["frame_count"] == 134400, fades
        assert_envelope(pcm(original["output_path"]), pcm(fades["output_path"]), 600,3400,50,50,-300)
        shorter = resumed.send({"command":"apply","request_key":"shorter","base":saved["base"],"gain_centibels":-300,"trim":{"start_millis":700,"end_millis":900},"fades":{"in_millis":25,"out_millis":25}})
        assert shorter["ok"], shorter
        shorter_preview = resumed.send({"command":"preview","base":shorter["base"],"gain_centibels":-300})
        assert shorter_preview["ok"] and shorter_preview["audio"]["frame_count"] == 9600, shorter_preview
        assert_envelope(pcm(original["output_path"]), pcm(shorter_preview["output_path"]),700,900,25,25,-300)
        assert resumed.send(apply) == saved
        assert resumed.send({"command":"snapshot"})["base"] == shorter["base"]
        report["tests"].append({"test":"deadline_cleanup_new_process_replay_omitted_controls_and_absolute_retrim","status":"pass"})
        resumed.close()
        assert sha(source) == original_hash
        owned = next((session / "media").glob("*/*.wav"))
        assert sha(owned) == original_hash
        if args.legacy_session:
            legacy_root = session.parent / "legacy-gain-session"
            shutil.copytree(args.legacy_session, legacy_root)
            prior = json.loads(args.legacy_transcript.read_text())
            legacy = Client(app, root, "legacy", resume=legacy_root)
            clients.append(legacy)
            assert legacy.ready["ok"], legacy.ready
            old_apply = {"command":"apply","request_key":"gain1","base":prior["ready"]["snapshot"]["base"],"gain_centibels":-600}
            old_receipt = next(item["response"] for item in prior["requests"] if item["response"].get("command") == "apply" and item["response"].get("request_key") == "gain1" and item["response"].get("ok"))
            assert legacy.send(old_apply) == old_receipt
            assert legacy.send({"command":"snapshot"})["base"] == legacy.ready["snapshot"]["base"]
            report["tests"].append({"test":"previous_binary_gain_receipt_replayed_without_reapply","status":"pass","old_request_hash":old_receipt["request_hash"]})
            legacy.close()
        report["status"] = "passed"
    except BaseException as error:
        report["status"] = "failed"
        report["error"] = repr(error)
        raise
    finally:
        for index, client in enumerate(clients):
            (root / f"transcript-{index}.json").write_text(json.dumps({"ready":client.ready,"requests":client.transcript},indent=2))
            if client.proc.poll() is None:
                client.proc.terminate(); client.proc.wait(timeout=10)
            client.log.close()
        (root / "report.json").write_text(json.dumps(report,indent=2))
    print(json.dumps(report,indent=2))


if __name__ == "__main__":
    main()
