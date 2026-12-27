"""Harness tests. Run with python3 -B tools/port/test_check_warm.py."""

import io
import json
import subprocess
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import check_warm as warm


class Harness(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.project = self.root / "web"
        self.project.mkdir()
        self.source = self.project / "a.ts"
        self.source.write_bytes(b"export {};\n")
        self.keep = self.root / "kept"

    def check(self, *options, image=True, results=()):
        replies = iter(results)

        def run(command, **kwargs):
            if command[1] == "--check-cache":
                cache = Path(command[2])
                path = cache / "a.image.warm"
                path.write_bytes(b"image" if image else b"")
                path.chmod(0o700)
                return subprocess.CompletedProcess(command, 0, b"", b"")
            reply = next(replies)
            if isinstance(reply, Exception):
                raise reply
            return subprocess.CompletedProcess(command, *reply)

        args = ["check_warm", str(self.root), str(self.project), "--edits", "1", "--keep", str(self.keep), *options]
        with patch.object(sys, "argv", args), patch.object(subprocess, "run", run), redirect_stdout(io.StringIO()), \
                patch.object(warm, "edit", lambda rng, text, siblings: text + "// edit\n"):
            return warm.main()

    def tearDown(self):
        self.assertEqual(self.source.read_bytes(), b"export {};\n")

    def test_missing_image(self):
        self.assertEqual(self.check(image=False), 1)
        self.assertEqual(self.check("--allow-missing", image=False), 0)

    def test_dead_writer(self):
        (self.root / "a.state").write_text("123456")
        self.assertIn("timeout", warm.wait_image(self.root, 0.01)[1])

    def test_timeout_is_not_an_allowed_skip(self):
        with patch.object(warm, "wait_image", return_value=(None, "timeout after 1s")):
            self.assertEqual(self.check("--allow-missing", image=False), 1)

    def test_writer_publishes_after_start(self):
        image = self.root / "a.image.warm"
        image.touch(mode=0o700)
        state = self.root / "a.image.state"
        state.write_text("123456")
        def finish(_):
            image.write_bytes(b"ready")
            state.write_text("ready")
        with patch.object(warm.time, "sleep", finish):
            self.assertEqual(warm.wait_image(self.root, 1), (image, ""))

    def test_refusal_is_not_coverage(self):
        self.assertEqual(self.check("--min-answers", "1", results=[(124, b"", b"")]), 1)

    def test_full_fallback_is_not_coverage(self):
        self.assertEqual(self.check(results=[(123, b"", b"")]), 0)
        self.assertEqual(self.check("--min-answers", "1", results=[(123, b"", b"")]), 1)

    def test_crash_is_not_an_answer(self):
        self.assertEqual(self.check(results=[(-9, b"", b""), (0, b"", b"")]), 1)

    def test_same_diagnostics(self):
        self.assertEqual(self.check("--min-answers", "1", results=[(102, b"error", b""), (2, b"error", b"")]), 0)

    def test_keep_raw_bytes_and_cumulative_edit(self):
        self.assertEqual(self.check("--edits", "2", results=[
            (100, b"", b""), (0, b"", b""), (102, b"\xff", b""), (2, b"\xfe", b"")]), 1)
        case, = self.keep.iterdir()
        self.assertEqual((case / "before/a.ts").read_bytes(), self.source.read_bytes())
        self.assertEqual((case / "after/a.ts").read_bytes(), self.source.read_bytes() + b"// edit\n" * 2)
        self.assertEqual((case / "warm.stdout").read_bytes(), b"\xff")
        self.assertEqual(json.loads((case / "case.json").read_text())["attempt"], 2)

    def test_timeout_restores_unaccepted_edit(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            self.check(results=[subprocess.TimeoutExpired("image", 300)])


if __name__ == "__main__":
    unittest.main()
