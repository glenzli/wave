#!/usr/bin/env python3
"""Real packaged Echo stdio contract, exclusively synthetic audio/private catalogs.

The only direct SQLite writes inject/remove a named failure trigger in this test's
own catalog. No editing or provenance is authored through SQLite by the consumer.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import selectors
import shutil
import sqlite3
import struct
import subprocess
import time
import wave


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def synth(path, seconds):
    with wave.open(str(path), "wb") as output:
        output.setparams((1, 2, 44100, 0, "NONE", "not compressed"))
        chunk = b"".join(struct.pack("<h", round(6000 * math.sin(2 * math.pi * 440 * n / 44100))) for n in range(44100))
        for _ in range(int(seconds)):
            output.writeframesraw(chunk)
        output.writeframesraw(chunk[:round((seconds % 1) * 44100) * 2])


def pcm(path):
    raw = Path(path).read_bytes()
    assert raw[:4] in (b"RIFF", b"RF64") and raw[8:12] == b"WAVE"
    offset = 12
    fields = None
    while offset + 8 <= len(raw):
        tag, size = struct.unpack_from("<4sI", raw, offset)
        body = raw[offset + 8:offset + 8 + size]
        if tag == b"fmt ":
            fields = struct.unpack_from("<HHIIHH", body)
        if tag == b"data":
            assert fields is not None
            assert fields[1] == 2 and fields[2] == 48000 and fields[5] == 24, fields
            return body
        offset += 8 + size + (size & 1)
    raise AssertionError("missing PCM data")


def rms(data):
    values = (int.from_bytes(data[i:i + 3], "little", signed=True) for i in range(0, len(data), 3))
    return math.sqrt(sum(x * x for x in values) / (len(data) // 3))


class Client:
    def __init__(self, app, root, label, source=None, resume=None, project=None, project_hash=None):
        self.log = (root / (label + "-stderr.log")).open("wb")
        env = {key:value for key,value in os.environ.items() if not key.startswith("ECHO_DEBUG_")}
        env.update(ECHO_DEBUG_EDITOR_SESSION_HOME=str(root / "sessions"), ECHO_INFER_ENDPOINT="http://127.0.0.1:1")
        arguments = (["--project", str(project), "--project-hash", project_hash] if project is not None
                     else ["--input" if source else "--resume-tool", str(source or resume)])
        self.proc = subprocess.Popen([str(app), "--editor-stdio", *arguments], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.log, env=env, bufsize=0)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.proc.stdout, selectors.EVENT_READ)
        self.ready = self.read()
        self.transcript = []

    def read(self):
        line = bytearray()
        deadline = time.monotonic() + 45
        while True:
            assert self.selector.select(max(0, deadline - time.monotonic())), "stdio response timeout"
            char = os.read(self.proc.stdout.fileno(), 1)
            assert char, "stdio closed unexpectedly"
            if char == b"\n":
                return json.loads(line)
            line.extend(char)
            assert len(line) < 256 * 1024, "unbounded response"

    def raw(self, data):
        start = time.perf_counter()
        self.proc.stdin.write(data + b"\n")
        response = self.read()
        self.transcript.append({"elapsed_ms": round((time.perf_counter() - start) * 1000, 3), "response": response})
        return response

    def send(self, value):
        return self.raw(json.dumps(value, separators=(",", ":")).encode())

    def close(self):
        if self.proc.poll() is None:
            self.send({"command": "quit"})
            assert self.proc.wait(timeout=10) == 0
        self.selector.close()
        self.log.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--skip-performance", action="store_true", help="Run correctness without the coordinated 60-second performance sample.")
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    root = args.output.resolve()
    root.mkdir(parents=True, exist_ok=False)
    source = root / "synthetic-44100-mono.wav"
    synth(source, 0.5)
    original_hash = sha(source)
    records = []
    clients = []
    report = {"binary": str(app), "binary_sha256": sha(app), "platform": platform.platform(), "input_sha256": original_hash, "input_sample_rate": 44100, "input_frames": 22050, "results": records}
    try:
        client = Client(app, root, "first", source=source)
        clients.append(client)
        assert client.ready["ok"], client.ready
        snapshot = client.ready["snapshot"]
        base = snapshot["base"]
        session = Path(snapshot["session_root"])
        report["session"] = str(session)
        assert session.parent == root / "sessions-Tools"
        assert not (root / "sessions").exists(), "tool roots must not enter GUI recovery discovery"
        assert snapshot["source_bytes_verified"] and snapshot["source_sample_rate"] == 44100
        assert base["adjustment_revision"] == 0
        capabilities = client.send({"command": "capabilities"})
        assert capabilities["cancellation"] == "per_render_deadline"
        records.append({"test": "new_private_session_real_source_verified", "status": "pass"})
        for raw in (b"", b"{", b'{"command":"snapshot","extra":1}', b'{"command":"snapshot","command":"quit"}', b'\xff'):
            assert client.raw(raw)["ok"] is False
        assert client.raw(b"x" * 65537)["error"]["code"] == "request_too_large"
        assert client.send({"command": "snapshot"})["ok"]
        for gain in (-2401, 1201):
            assert client.send({"command": "preview", "base": base, "gain_centibels": gain})["ok"] is False
        for timeout in (0, 30001):
            assert client.send({"command": "preview", "base": base, "gain_centibels": 0, "timeout_ms": timeout})["ok"] is False
        records.append({"test": "bounded_strict_json_and_numeric_validation_recovery", "status": "pass"})
        pre0 = client.send({"command": "preview", "base": base, "gain_centibels": 0})
        pre6 = client.send({"command": "preview", "base": base, "gain_centibels": -600})
        assert pre0["ok"] and pre6["ok"], (pre0, pre6)
        assert pre6["audio"]["frame_count"] == 24000
        ratio = rms(pcm(pre6["output_path"])) / rms(pcm(pre0["output_path"]))
        assert abs(ratio - 10 ** (-6 / 20)) < 0.0001, ratio
        assert client.send({"command": "snapshot"})["base"] == base
        records.append({"test": "real_native_preview_no_append_gain_pcm", "status": "pass", "rms_ratio": ratio, "output_frames": 24000})
        apply1 = {"command": "apply", "request_key": "gain1", "base": base, "gain_centibels": -600}
        receipt1 = client.send(apply1)
        assert receipt1["ok"] and receipt1["base"]["adjustment_revision"] > 0, receipt1
        assert client.send(apply1) == receipt1
        assert client.send(dict(apply1, gain_centibels=-601))["error"]["code"] == "request_key_conflict"
        assert client.send(dict(apply1, request_key="stale"))["error"]["code"] == "base_conflict"
        export1 = {"command": "export", "request_key": "export1", "base": receipt1["base"], "destination": str(root / "export1.wav")}
        result1 = client.send(export1)
        assert result1["ok"] and result1["export_id"] > 0, result1
        assert pcm(result1["output_path"]) == pcm(pre6["output_path"])
        receipt2 = client.send({"command": "apply", "request_key": "gain2", "base": receipt1["base"], "gain_centibels": -300})
        assert receipt2["ok"]
        assert client.send(apply1) == receipt1
        assert client.send(export1) == result1
        assert client.send({"command": "snapshot"})["base"] == receipt2["base"]
        records.append({"test": "cas_durable_apply_export_replay_after_new_revision", "status": "pass", "export_id": result1["export_id"]})
        owned = next((session / "media").glob("*/*.wav"))
        owned_hash = sha(owned)
        symlink = root / "symlink-original.wav"
        symlink.symlink_to(owned)
        hardlink = root / "hardlink-original.wav"
        os.link(owned, hardlink)
        dangling = root / "dangling.wav"
        dangling.symlink_to(root / "absent.wav")
        for i, target in enumerate((owned, source, symlink, hardlink, dangling, Path(result1["output_path"]))):
            rejected = client.send({"command": "export", "request_key": "reject" + str(i), "base": receipt2["base"], "destination": str(target)})
            assert rejected["ok"] is False, rejected
        assert sha(owned) == owned_hash and sha(source) == original_hash
        records.append({"test": "original_symlink_hardlink_existing_and_dangling_destinations_preserved", "status": "pass"})
        other = Client(app, root, "locked", resume=session)
        clients.append(other)
        assert other.ready["ok"] is False and other.proc.wait(timeout=10) == 2
        records.append({"test": "second_process_exclusive_session_lock", "status": "pass"})
        database = session / "catalog.sqlite"
        with sqlite3.connect(database) as db:
            db.execute("CREATE TRIGGER test_stdio_reject_export BEFORE INSERT ON render_exports BEGIN SELECT RAISE(ABORT,'synthetic test provenance failure'); END")
        partial_request = {"command": "export", "request_key": "partial", "base": receipt2["base"], "destination": str(root / "partial.wav")}
        partial = client.send(partial_request)
        assert partial["status"] == "published_unrecorded" and Path(partial["output_path"]).is_file(), partial
        partial_hash = sha(partial["output_path"])
        assert client.send({"command": "apply", "request_key": "pending-block", "base": receipt2["base"], "gain_centibels": 0})["error"]["code"] == "pending_export"
        client.close()
        with sqlite3.connect(database) as db:
            db.execute("DROP TRIGGER test_stdio_reject_export")
        resumed = Client(app, root, "resumed", resume=session)
        clients.append(resumed)
        assert resumed.ready["ok"] and resumed.ready["snapshot"]["pending_export_request_key"] == "partial"
        recovered = resumed.send(partial_request)
        assert recovered["ok"] and recovered["export_id"] > result1["export_id"], recovered
        assert sha(recovered["output_path"]) == partial_hash
        assert not Path(partial["candidate_path"]).exists()
        assert resumed.send(partial_request) == recovered
        assert resumed.send(apply1) == receipt1
        assert resumed.send({"command": "snapshot"})["base"] == receipt2["base"]
        with sqlite3.connect(database) as db:
            assert db.execute("SELECT count(*) FROM render_exports").fetchone()[0] == 2
            for table in ("jobs", "scan_roots", "analysis_records"):
                assert db.execute("SELECT count(*) FROM " + table).fetchone()[0] == 0
        records.append({"test": "real_render_partial_failure_new_process_recovery_no_duplicate_provenance", "status": "pass", "partial_status": partial["status"], "recovered_export_id": recovered["export_id"]})
        resumed.close()
        # Ordinary private GUI sessions are not adopted merely because they have a Catalog.
        ordinary = session.parent / "ordinary"
        shutil.copytree(session, ordinary)
        with sqlite3.connect(ordinary / "catalog.sqlite") as db:
            db.execute("DELETE FROM catalog_meta WHERE key='editor_tool_v1/session_id'")
        ordinary_before = sha(ordinary / "catalog.sqlite")
        rejected = Client(app, root, "ordinary", resume=ordinary)
        clients.append(rejected)
        assert not rejected.ready["ok"] and rejected.proc.wait(timeout=10) == 2
        assert sha(ordinary / "catalog.sqlite") == ordinary_before
        # Same-size private media tampering must be rejected on fresh process open.
        data = bytearray(owned.read_bytes()); data[50] ^= 1; owned.write_bytes(data)
        changed = Client(app, root, "changed-media", resume=session)
        clients.append(changed)
        assert not changed.ready["ok"] and changed.proc.wait(timeout=10) == 2
        data[50] ^= 1; owned.write_bytes(data)
        assert sha(owned) == owned_hash and sha(source) == original_hash
        records.append({"test": "resume_refuses_ordinary_session_and_same_size_changed_source", "status": "pass"})
        crashed = session.parent / "hot-journal"
        shutil.copytree(session, crashed)
        crashed_database = crashed / "catalog.sqlite"
        writer_code = """import sqlite3,sys
c=sqlite3.connect(sys.argv[1])
c.execute('PRAGMA cache_size=1')
c.execute('BEGIN IMMEDIATE')
for i in range(32):
    c.execute('INSERT INTO catalog_meta(key,value) VALUES(?,?)',('crash-fixture-'+str(i),'x'*20000))
print('uncommitted',flush=True)
sys.stdin.read()
"""
        writer = subprocess.Popen([os.sys.executable, "-c", writer_code, str(crashed_database)], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        assert writer.stdout.readline() == b"uncommitted\n"
        writer.kill(); writer.wait(timeout=10)
        journal = Path(str(crashed_database) + "-journal")
        assert journal.stat().st_size > 512 and journal.read_bytes()[:8] != b"\x00" * 8
        journal_before, crashed_before = sha(journal), sha(crashed_database)
        crashed_client = Client(app, root, "hot-journal", resume=crashed)
        clients.append(crashed_client)
        assert crashed_client.ready["error"]["code"] == "session_recovery_required", crashed_client.ready
        assert crashed_client.proc.wait(timeout=10) == 2
        assert sha(journal) == journal_before and sha(crashed_database) == crashed_before
        records.append({"test": "real_hot_journal_refused_without_mutation", "status": "pass", "recovery": "explicitly_unsupported"})

        if not args.skip_performance:
            large = root / "synthetic-60s.wav"
            synth(large, 60)
            perf = Client(app, root, "performance", source=large)
            clients.append(perf)
            assert perf.ready["ok"]
            perfbase = perf.ready["snapshot"]["base"]
            cancel = perf.send({"command": "preview", "base": perfbase, "gain_centibels": 0, "timeout_ms": 1})
            assert cancel["ok"] is False, cancel
            assert not list((Path(perf.ready["snapshot"]["session_root"]) / "cache/tool-previews").glob("*"))
            samples = []
            for gain in (0, -600, -600):
                result = perf.send({"command": "preview", "base": perfbase, "gain_centibels": gain})
                assert result["ok"] and result["audio"]["frame_count"] == 2880000, result
                samples.append({"gain_centibels": gain, "elapsed_ms": perf.transcript[-1]["elapsed_ms"], "output_bytes": result["audio"]["size_bytes"]})
            assert perf.send({"command": "snapshot"})["base"] == perfbase
            records.append({"test": "deadline_cleanup_retry_and_60s_native_render_baseline", "status": "pass", "cancel_code": cancel["error"]["code"], "samples": samples})
            perf.close()
        report["status"] = "passed"
    except BaseException as error:
        report["status"] = "failed"
        report["error"] = repr(error)
        raise
    finally:
        for index, client in enumerate(clients):
            (root / ("transcript-" + str(index) + ".json")).write_text(json.dumps({"ready": client.ready, "requests": client.transcript}, ensure_ascii=False, indent=2))
            if client.proc.poll() is None:
                client.proc.terminate()
                client.proc.wait(timeout=10)
            client.log.close()
        (root / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
