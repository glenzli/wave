#!/usr/bin/env python3
"""Exercise real packaged Wave / Vox requests with isolated synthetic source projects.

prepare emits one request per mode from the Qt independent editor. Generate and
return actual Vox audio for each listed request, then apply and reopen in Wave.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import wave

MODES = ("overlay", "replace", "insert")
DEFAULT_BINARY = Path(__file__).resolve().parents[2] / ".wave-local-build/current-debug/Wave.app/Contents/MacOS/Wave"


def inputs(root: Path):
    paths = []
    for index, hz in enumerate((310, 570)):
        path = root / f"source-{index}.wav"
        if not path.exists():
            with wave.open(str(path), "wb") as out:
                out.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
                out.writeframes(b"".join(struct.pack("<h", int(3000*math.sin(2*math.pi*hz*i/24000))) for i in range(24000*5)))
        paths.append(path)
    return paths


def sha(path: Path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(binary, root, mode, phase, args):
    report = root / f"{mode}-{phase}.json"
    report.unlink(missing_ok=True)
    env = os.environ.copy()
    for flag in list(env):
        if flag.startswith("ECHO_DEBUG_") or flag.startswith("WAVE_DEBUG_"):
            del env[flag]
    env.update(
        QT_QPA_PLATFORM="offscreen",
        ECHO_DEBUG_INDEPENDENT_ROOT=str(root),
        ECHO_DEBUG_INDEPENDENT_REPORT=str(report),
        WAVE_DEBUG_VOX_MODE=mode,
        WAVE_DEBUG_VOX_PHASE=phase,
        WAVE_DEBUG_TEST_PROFILE=str(root / "profile"),
    )
    log = report.with_suffix(".log")
    with log.open("wb") as output:
        subprocess.run([str(binary), *map(str,args)], env=env, stdout=output,
                       stderr=subprocess.STDOUT, timeout=150, check=True)
    result = json.loads(report.read_text())
    if not result.get("ok"):
        raise RuntimeError(f"{mode} {phase}: {result}")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("command", choices=["prepare", "apply", "standalone", "legacy", "launch"])
    parser.add_argument("--binary", type=Path, default=DEFAULT_BINARY)
    parser.add_argument("--result", type=Path, help="Vox result.json for standalone mode")
    parser.add_argument("--mode", choices=MODES)
    args = parser.parse_args()
    root = args.root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    binary=args.binary.resolve()
    if args.command == "standalone":
        if not args.result: parser.error("--result is required")
        print(json.dumps(run(binary, root, "standalone", "standalone", ["--vox-clip", args.result.resolve()]),ensure_ascii=False,indent=2))
        return
    files = inputs(root)
    before = {str(p):sha(p) for p in files}
    if args.command == "launch":
        os.environ["VOX_WORKBENCH_DATA_DIR"] = str(root / "vox-workbench")
        result=run(binary,root,"overlay","launch",["--edit",*files])
        print(json.dumps(result,ensure_ascii=False,indent=2))
        # Vox opens its own native project in the isolated QA root. The user
        # or caller may then operate that fixture window and return the voice.
        return
    if args.command == "legacy":
        legacy=root/"legacy.echo"
        original=root/"overlay.wave"
        if not original.exists(): parser.error("prepare overlay first")
        if legacy.exists(): parser.error("legacy fixture already exists")
        legacy.write_bytes(original.read_bytes())
        frozen=sha(legacy)
        result=run(binary,root,"legacy","legacy",["--project",legacy])
        assert sha(legacy)==frozen
        print(json.dumps(result,ensure_ascii=False,indent=2))
        return
    reports = {}
    for mode in (args.mode,) if args.mode else MODES:
        if args.command == "prepare":
            reports[mode] = run(binary, root, mode, "prepare", ["--edit", *files])
        else:
            reports[mode] = {"applied":run(binary,root,mode,"apply",["--project",root/f"{mode}.wave"]),
                             "reopened":run(binary,root,mode,"reopen",["--project",root/f"{mode}-applied.wave"])}
    assert before == {str(p):sha(p) for p in files}, "source audio changed"
    target=root/f"{args.command}-{args.mode or 'all'}-summary.json"
    if args.command == "prepare" and args.mode in (None, "overlay"):
        # Stable integration path, also convenient for a one-mode fixture.
        (root / "prepare-summary.json").write_text(json.dumps(reports,ensure_ascii=False,indent=2))
    target.write_text(json.dumps(reports,ensure_ascii=False,indent=2))
    print(target)
    print(json.dumps(reports,ensure_ascii=False,indent=2))


if __name__ == "__main__":
    main()
