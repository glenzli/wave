#!/usr/bin/env python3
"""Actual original Echo CLI edit/reopen/export and optional Qt interoperability.
All media and catalogs are synthetic. No inference, live devices or global GUI.
The optional 60-second benchmark requires the coordinator's native build window.
"""
import argparse
import json
import os
from pathlib import Path
import platform
import selectors
import sqlite3
import subprocess
from test_editor_stdio import Client, pcm, sha, synth
from test_editor_stdio_composition import fixture, assert_envelope, assert_same_quantized_audio
from test_editor_stdio_handoff import gui


class CliClient(Client):
    def __init__(self, cli, root, label, source=None, resume=None, project=None, project_hash=None):
        self.log = (root / (label + "-stderr.log")).open("wb")
        env = {key: value for key, value in os.environ.items() if not key.startswith("ECHO_DEBUG_")}
        env["ECHO_INFER_ENDPOINT"] = "http://127.0.0.1:1"
        session = resume or root / "sessions-Tools" / label
        session.parent.mkdir(parents=True, exist_ok=True)
        arguments = (["--resume"] if resume else ["--project", str(project), "--project-hash", project_hash]
                     if project else ["--input", str(source)])
        self.proc = subprocess.Popen([str(cli), "edit", "run", "--session", str(session), *arguments],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.log,
                                     cwd=root, env=env, bufsize=0)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.proc.stdout, selectors.EVENT_READ)
        self.ready = self.read()
        self.transcript = []

    def raw(self, data):
        response = super().raw(data)
        self.transcript[-1]["request_utf8"] = data.decode("utf-8", errors="replace")[:65537]
        self.transcript[-1]["request_bytes"] = len(data)
        return response


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--desktop-app", type=Path)
    parser.add_argument("--gui", action="store_true")
    parser.add_argument("--blake3-command", type=Path)
    parser.add_argument("--performance", action="store_true")
    args = parser.parse_args()
    if args.gui and (not args.desktop_app or not args.blake3_command):
        parser.error("--gui requires --desktop-app and --blake3-command")
    cli, root = args.cli.resolve(strict=True), args.output.resolve()
    app = args.desktop_app.resolve(strict=True) if args.desktop_app else None
    root.mkdir(parents=True, exist_ok=False)
    clients, records = [], []
    report = {"binary": str(cli), "binary_sha256": sha(cli), "platform": platform.platform(),
              "desktop_binary": str(app) if app else None, "desktop_sha256": sha(app) if app else None,
              "benchmark": args.performance, "tests": records, "inference_jobs": 0}

    def client(label, **kwargs):
        value = CliClient(cli, root, label, **kwargs)
        clients.append(value)
        return value

    def rejected(value, code=None):
        assert not value["ok"], value
        if code:
            assert value["error"]["code"] == code, value

    try:
        discovered = subprocess.run([str(cli), "capabilities"], cwd=root, text=True,
                                    capture_output=True, timeout=15, check=True)
        contract = json.loads(discovered.stdout)
        assert contract["infer"]["state"] == "not_probed"
        assert not contract["full_desktop_parity"] and not contract["headless_editor"]["host_render"]["infer_required"]
        assert list(root.iterdir()) == [], "static discovery must not create a session"
        (root / "capabilities.json").write_text(json.dumps(contract, indent=2))
        source = root / "合成 # original.wav"
        fixture(source)
        source_hash = sha(source)
        report.update(input_sha256=source_hash, input_sample_rate=44100, input_frames=220500)
        empty = root / "empty.wav"
        empty.touch()
        invalid = client("empty-input", source=empty)
        rejected(invalid.ready)
        assert invalid.proc.wait(timeout=10) != 0
        first = client("first", source=source)
        assert first.ready["ok"], first.ready
        initial = first.ready["snapshot"]
        base, session = initial["base"], Path(initial["session_root"])
        assert initial["source_sample_rate"] == 44100 and initial["source_bytes_verified"]
        assert base["adjustment_revision"] == 0
        assert first.send({"command": "capabilities"}) == contract["headless_editor"]
        for raw in (b"", b"{", b'{"command":"snapshot","extra":1}',
                    b'{"command":"snapshot","command":"quit"}', b"\xff"):
            rejected(first.raw(raw))
        rejected(first.raw(b"x" * 65537), "request_too_large")
        assert first.send({"command": "snapshot"})["base"] == base
        locked = client("cli-locked", resume=session)
        rejected(locked.ready, "session_locked")
        assert locked.proc.wait(timeout=10) != 0
        if app:
            qt_locked = Client(app, root, "qt-locked", resume=session)
            clients.append(qt_locked)
            rejected(qt_locked.ready, "session_locked")
            assert qt_locked.proc.wait(timeout=10) != 0
        records.append({"test": "stateless_discovery_empty_input_strict_transport_and_exclusive_cli", "status": "pass"})

        parameters = {"base": base, "gain_centibels": -600,
                      "trim": {"start_millis": 600, "end_millis": 3400},
                      "fades": {"in_millis": 250, "out_millis": 400}}
        db_before = sha(session / "catalog.sqlite")
        plan = first.send(dict(command="validate", **parameters))
        assert plan["ok"] and plan["planned_output_duration_millis"] == 2800, plan
        for bad in [dict(parameters, gain_centibels=0.5), dict(parameters, gain_centibels=1201),
                    dict(parameters, trim={"start_millis": 900, "end_millis": 900}),
                    dict(parameters, fades={"in_millis": 2000, "out_millis": 2000})]:
            rejected(first.send(dict(command="validate", **bad)))
        assert sha(session / "catalog.sqlite") == db_before
        original = first.send({"command": "preview", "base": base, "gain_centibels": 0})
        assert original["ok"], original
        preview = first.send(dict(command="preview", **parameters))
        assert preview["ok"] and preview["audio"]["frame_count"] == 134400, preview
        assert preview["proposed_graph_hash_blake3"] == plan["proposed_graph_hash_blake3"]
        residual = assert_envelope(pcm(original["output_path"]), pcm(preview["output_path"]), 600, 3400, 250, 400, -600)
        assert sha(session / "catalog.sqlite") == db_before
        cache_before = sorted(str(path) for path in (session / "cache/tool-previews").iterdir())
        cancelled = first.send({"command": "preview", "base": base, "gain_centibels": 0, "timeout_ms": 1})
        rejected(cancelled, "render_cancelled")
        assert sorted(str(path) for path in (session / "cache/tool-previews").iterdir()) == cache_before
        rejected(first.send(dict(command="apply", request_key="edit", expected_graph_hash_blake3="0" * 64, **parameters)), "reviewed_graph_conflict")
        request = dict(command="apply", request_key="edit", expected_graph_hash_blake3=plan["proposed_graph_hash_blake3"], **parameters)
        saved = first.send(request)
        assert saved["ok"] and saved["base"]["adjustment_revision"] > 0, saved
        assert first.send(request) == saved
        rejected(first.send(dict(request, gain_centibels=-300)), "request_key_conflict")
        rejected(first.send(dict(request, request_key="stale")), "base_conflict")
        first.close()
        records.append({"test": "native_pcm_trim_fades_gain_deadline_cleanup_and_cas", "status": "pass", "relative_pcm_residual": residual})

        reopened = client("reopened", resume=session)
        assert reopened.ready["snapshot"]["base"] == saved["base"]
        assert reopened.send(request) == saved
        delivery = {"command": "export", "request_key": "delivery", "base": saved["base"], "destination": str(root / "交付 # final.wav")}
        exported = reopened.send(delivery)
        assert exported["ok"] and exported["export_id"] > 0, exported
        difference = assert_same_quantized_audio(pcm(exported["output_path"]), pcm(preview["output_path"]))
        assert reopened.send(delivery) == exported
        owned = next((session / "media").glob("*/*.wav"))
        owned_hash = sha(owned)
        symlink, hardlink = root / "source-symlink.wav", root / "source-hardlink.wav"
        symlink.symlink_to(owned)
        os.link(owned, hardlink)
        for index, path in enumerate([owned, symlink, hardlink, source, Path(exported["output_path"]) ]):
            value = reopened.send(dict(delivery, request_key=f"protected-{index}", destination=str(path)))
            rejected(value)
            if index < 3:
                assert "immutable original" in value["error"]["message"], value
        assert sha(owned) == owned_hash and sha(source) == source_hash
        handoff = reopened.send({"command": "handoff", "request_key": "project", "base": saved["base"], "destination": str(root / "handoff.echo")})
        assert handoff["ok"], handoff
        # Fault injection only in this synthetic tool Catalog. This trigger
        # changes no authored data; production business writes remain services.
        with sqlite3.connect(session / "catalog.sqlite") as database:
            database.execute("CREATE TRIGGER fail_headless_export BEFORE INSERT ON render_exports BEGIN SELECT RAISE(ABORT,'injected headless receipt failure'); END")
        recovery_request = dict(delivery, request_key="recover", destination=str(root / "recover.wav"))
        partial = reopened.send(recovery_request)
        rejected(partial, "pending_export")
        assert partial["status"] == "published_unrecorded" and partial["retain_candidate"], partial
        candidate, published = Path(partial["candidate_path"]), Path(partial["output_path"])
        assert candidate.is_file() and os.path.samefile(candidate, published)
        published_hash = sha(published)
        rejected(reopened.send({"command":"apply","base":saved["base"],"request_key":"blocked-edit","gain_centibels":0}), "pending_export")
        reopened.close()
        with sqlite3.connect(session / "catalog.sqlite") as database:
            database.execute("DROP TRIGGER fail_headless_export")
        again = client("again", resume=session)
        recovered = again.send(recovery_request)
        assert recovered["ok"] and recovered["status"] == "published", recovered
        assert sha(published) == published_hash and not candidate.exists()
        assert again.send(recovery_request) == recovered
        records.append({"test":"published_unrecorded_candidate_retained_across_cli_restart_and_recovered", "status":"pass"})
        assert again.send(delivery) == exported and again.send(request) == saved
        again.close()
        report["receipt"] = exported
        records.append({"test": "edit_persist_reopen_export_original_aliases_and_durable_replay", "status": "pass", "preview_export_pcm_max_lsb": difference})

        project = Path(handoff["output_path"])
        pinned = client("pinned", project=project, project_hash=handoff["output_hash_blake3"])
        assert pinned.ready["ok"], pinned.ready
        adopted = pinned.ready["snapshot"]
        assert adopted["base"]["session_id"] != base["session_id"]
        assert adopted["base"]["graph_hash_blake3"] == saved["base"]["graph_hash_blake3"]
        pinned_export = pinned.send({"command": "export", "base": adopted["base"], "request_key": "pinned", "destination": str(root / "pinned.wav")})
        assert pinned_export["ok"], pinned_export
        assert_same_quantized_audio(pcm(exported["output_path"]), pcm(pinned_export["output_path"]))
        pinned.close()
        records.append({"test": "pinned_project_new_identity_roundtrip", "status": "pass"})

        if app:
            qt = Client(app, root, "qt-project", project=project, project_hash=handoff["output_hash_blake3"])
            clients.append(qt)
            assert qt.ready["ok"], qt.ready
            qt_snapshot = qt.ready["snapshot"]
            lock_check = client("qt-to-cli-locked", resume=Path(qt_snapshot["session_root"]))
            rejected(lock_check.ready, "session_locked")
            assert lock_check.proc.wait(timeout=10) != 0
            qt_preview = qt.send({"command": "preview", "base": qt_snapshot["base"], "gain_centibels": -600})
            assert qt_preview["ok"], qt_preview
            qt_delta = assert_same_quantized_audio(pcm(qt_preview["output_path"]), pcm(exported["output_path"]))
            qt.close()
            migrated = client("qt-session-resume", resume=Path(qt_snapshot["session_root"]))
            assert migrated.ready["ok"] and migrated.ready["snapshot"]["base"] == qt_snapshot["base"]
            migrated.close()
            records.append({"test": "qt_cli_locks_both_directions_projection_pcm_and_session_resume", "status": "pass", "pcm_max_lsb": qt_delta})
        if args.gui:
            human = gui(app, root / "human", project)
            human_project = Path(human["facts"]["projectPath"])
            digest = subprocess.check_output([str(args.blake3_command.resolve(strict=True)), str(human_project)], text=True).split()[0]
            returned = client("human-return", project=human_project, project_hash=digest)
            assert returned.ready["ok"], returned.ready
            human_snapshot = returned.ready["snapshot"]
            human_export = returned.send({"command": "export", "base": human_snapshot["base"], "request_key": "human-return", "destination": str(root / "human-return.wav")})
            assert human_export["ok"], human_export
            human_delta = assert_same_quantized_audio(pcm(human_export["output_path"]), pcm(human["facts"]["humanExport"]))
            returned.close()
            records.append({"test": "offscreen_gui_saved_return_and_headless_export", "status": "pass", "pcm_max_lsb": human_delta})
            report["human"] = human
        if args.performance:
            large = root / "synthetic-60s.wav"
            synth(large, 60)
            perf = client("performance", source=large)
            assert perf.ready["ok"], perf.ready
            samples = []
            for gain in [0, -600, -600]:
                response = perf.send({"command": "preview", "base": perf.ready["snapshot"]["base"], "gain_centibels": gain})
                assert response["ok"] and response["audio"]["frame_count"] == 2880000, response
                samples.append({"gain_centibels": gain, "elapsed_ms": perf.transcript[-1]["elapsed_ms"], "output_bytes": response["audio"]["size_bytes"]})
            perf.close()
            report["performance"] = {"input_seconds": 60, "input_sample_rate": 44100, "input_channels": 1,
                                     "samples": samples, "scope": "debug_single_process_end_to_end_preview_including_source_verification_and_publication",
                                     "limitations": "three warm/cold mixed synthetic samples; no UI, inference, concurrency or production throughput claim"}
        assert sha(source) == source_hash
        report["status"] = "passed"
    except BaseException as error:
        report.update(status="failed", error=repr(error))
        raise
    finally:
        for index, value in enumerate(clients):
            (root / f"transcript-{index}.json").write_text(json.dumps({"ready": value.ready, "requests": value.transcript}, ensure_ascii=False, indent=2))
            if value.proc.poll() is None:
                value.proc.terminate()
                value.proc.wait(timeout=10)
            value.selector.close()
            value.log.close()
        (root / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
