import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SCRIPTS = Path(__file__).resolve().parents[1]


class BuildRetentionTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="wave retention ")))
        self.releases = self.root / "releases" / "debug"
        self.commands = self.root / "bin"
        self.commands.mkdir()
        self.process_check = self.commands / "pgrep"
        self.process_check.write_text("#!/bin/sh\nexit \"$WAVE_TEST_PGREP_STATUS\"\n")
        self.process_check.chmod(0o700)

    def release(self, name):
        path = self.releases / name
        path.mkdir(parents=True)
        (path / "build-manifest.txt").write_text("schema=wave-canonical-debug-build-v1\n")
        return path

    def prune(self, *args, process_status="1"):
        return subprocess.run([SCRIPTS / "prune_local_builds.sh", *args], check=True, env={
            **os.environ, "PATH": f"{self.commands}:{os.environ['PATH']}",
            "WAVE_LOCAL_BUILD_ROOT": str(self.root), "WAVE_TEST_PGREP_STATUS": process_status,
        }, capture_output=True, text=True).stdout

    def test_pinned_current_and_unverified_release_are_protected(self):
        pinned = self.release("reference")
        current = self.release("current")
        expired = self.release("expired")
        unmanaged = self.releases / "unmanaged"
        unmanaged.mkdir()
        alias = self.releases / "alias"
        alias.symlink_to(current)
        (self.root / "current-debug").symlink_to(current)
        self.prune("--pin-release", pinned.name)
        args = ("--releases", "--keep-releases", "0")
        self.assertIn("would-remove:", self.prune(*args))
        self.assertTrue(expired.exists())
        self.prune("--apply", *args)
        self.assertFalse(expired.exists())
        self.assertTrue(all(path.exists() for path in (pinned, current, unmanaged, alias)))
        self.prune("--unpin-release", pinned.name)
        self.prune("--apply", *args)
        self.assertFalse(pinned.exists())
        self.assertTrue(current.exists())

    def test_unavailable_process_listing_blocks_removal(self):
        release = self.release("release")
        self.assertIn("process check was unavailable",
                      self.prune("--apply", "--releases", "--keep-releases", "0", process_status="3"))
        self.assertTrue(release.exists())


class InterviewWorkspaceTest(unittest.TestCase):
    def test_probe_transient_workspace_cleans_up_after_failure(self):
        spec = importlib.util.spec_from_file_location("wave_interview", SCRIPTS / "test_wave_interview.py")
        interview = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(interview)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            project = root / "source.wave"
            project.touch()

            def interrupted(_app, _root, _phase, arguments, *, workspace, platform):
                self.assertEqual(arguments, ["--project", project])
                self.assertEqual(platform, "cocoa")
                (workspace / "generated.wav").write_bytes(b"test")
                raise RuntimeError("probe failed")

            with patch.object(interview, "run", side_effect=interrupted), self.assertRaisesRegex(
                RuntimeError, "probe failed"
            ):
                interview.transport_probe(None, root, "transport-tail", project, "cocoa", False)
            self.assertEqual(list(root.iterdir()), [project])


if __name__ == "__main__":
    unittest.main()
