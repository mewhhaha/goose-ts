"""Regression tests for the two random edit comparison tools."""

from contextlib import redirect_stdout
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import check_edits
import check_files


class Comparison(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.program = self.root / "source"
        self.program.mkdir()
        (self.program / "tsconfig.json").write_text("{}")
        (self.program / "file.ts").write_text("1")
        self.keep = self.root / "errors"
        self.args = ["test", str(self.root), str(self.program), "--edits", "1"]

    def edits(self, *runs):
        args = [*self.args, "--wait", "0", "--jobs", "1"]
        results = [r if isinstance(r, Exception) else subprocess.CompletedProcess([], *r) for r in runs]
        with patch.object(sys, "argv", args), patch.object(subprocess, "run", side_effect=results), redirect_stdout(io.StringIO()):
            return check_edits.main()

    def files(self, answer, full, setup=(0, b"", b"")):
        args = [*self.args, "--keep", str(self.keep)]
        results = [subprocess.CompletedProcess([], *r) for r in (setup, answer, full)]
        with patch.object(sys, "argv", args), patch.object(subprocess, "run", side_effect=results), \
                patch.object(check_files, "wait_image", return_value=(self.root / "a.image.warm", "")), \
                redirect_stdout(io.StringIO()):
            return check_files.main()

    def test_equal_failures_do_not_pass(self):
        ok = (0, b"", b"")
        for bad in ((-9, b"", b""), (70, b"", b"panic"), subprocess.TimeoutExpired("compiler", 300)):
            self.assertEqual(self.edits(bad, bad), 1)
            self.assertEqual(self.edits(ok, ok, bad, bad), 1)

    def test_compare_raw_diagnostics(self):
        ok = (0, b"", b"")
        self.assertEqual(self.edits(ok, ok, (2, b"\xff", b""), (2, b"\xfe", b"")), 1)
        self.assertEqual(self.edits(ok, ok, (2, b"err", b""), (2, b"err", b"")), 0)
        self.assertEqual(self.files((102, b"err", b""), (2, b"err", b"")), 0)
        self.assertEqual(self.files((102, b"err\r\n", b""), (2, b"err\n", b"")), 1)

    def test_preserve_stderr_and_replays(self):
        for message in (b"\xff", b"\xfe"):
            self.assertEqual(self.files((100, b"", message), (0, b"", b"")), 1)
        self.assertEqual({p.read_bytes() for p in self.keep.glob("*/warm.stderr")}, {b"\xff", b"\xfe"})

    def test_file_check_needs_a_real_answer(self):
        for code in (123, 124):
            self.assertEqual(self.files((code, b"", b""), (0, b"", b"")), 1)
        with self.assertRaisesRegex(RuntimeError, "cache setup"):
            self.files((100, b"", b""), (0, b"", b""), setup=(70, b"", b""))
        with self.assertRaisesRegex(RuntimeError, "full check"):
            self.files((170, b"", b""), (70, b"", b""))


if __name__ == "__main__":
    unittest.main()
