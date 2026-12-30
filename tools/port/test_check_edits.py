"""Regression tests for the two random edit comparison tools."""

from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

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

    def test_unchanged_sources_do_not_count_as_edits(self):
        with patch.object(check_files, "edit", return_value="drop missing import"):
            self.assertEqual(self.files((100, b"", b""), (0, b"", b"")), 1)
            # Reuse of unchanged files must also preserve the diagnostics.
            self.assertEqual(self.files((100, b"wrong", b""), (0, b"", b"")), 1)
            self.assertEqual([p.read_bytes() for p in self.keep.glob("*/warm.stdout")], [b"wrong"])

    def test_edit_state_counts_renames_and_byte_changes(self):
        state = check_files.source_state(self.program)
        (self.program / "file.ts").rename(self.program / "moved.ts")
        self.assertNotEqual(state, check_files.source_state(self.program))
        (self.program / "moved.ts").rename(self.program / "file.ts")
        self.assertEqual(state, check_files.source_state(self.program))
        (self.program / "file.ts").write_bytes(b"1\r\n")
        self.assertNotEqual(state, check_files.source_state(self.program))

    def test_copy_does_not_target_itself_or_a_previous_copy(self):
        source = self.program / "new55.ts"
        source.write_text("export const n = 1")
        previous = self.program / "new55_1.ts"
        previous.write_text("previous")
        choose = Mock()
        choose.choice.side_effect = ["copy", source, source, ""]
        choose.randrange.return_value = 55
        check_files.edit(self.program, [self.program], choose)
        self.assertEqual(previous.read_text(), "previous")
        self.assertEqual((self.program / "new55_2.ts").read_text(), "export const n = 1")
        self.assertIn("import './new55_2';", source.read_text())

    def test_rename_keeps_both_declarations_and_rewrites_the_import(self):
        source = self.program / "a.d.ts"
        source.write_text("export interface A {}")
        occupied = self.program / "renamed_a.d.ts"
        occupied.write_text("export interface Other {}")
        client = self.program / "file.ts"
        client.write_text("import { A } from './a';")
        choose = Mock()
        choose.choice.side_effect = ["rename", source, client]
        check_files.edit(self.program, [self.program], choose)
        self.assertFalse(source.exists())
        self.assertEqual(occupied.read_text(), "export interface Other {}")
        self.assertEqual((self.program / "renamed_a_1.d.ts").read_text(), "export interface A {}")
        self.assertIn("from './renamed_a_1'", client.read_text())

    def test_file_edits_do_not_depend_on_the_worker_count(self):
        extra = self.root / "second"
        extra.mkdir()
        (extra / "tsconfig.json").write_text("{}")
        (extra / "file.ts").write_text("2")

        def replay(jobs):
            samples = {}

            def check(program, options, choose, counts):
                samples[program.name] = choose.random()
                counts["right"] += 1

            report = self.root / f"{jobs}.jsonl"
            args = [*self.args[:3], str(extra), "--jobs", str(jobs), "--report", str(report)]
            with patch.object(sys, "argv", args), patch.object(check_files, "check", check), redirect_stdout(io.StringIO()) as out:
                self.assertEqual(check_files.main(), 0)
            self.assertIn("visited 2/2", out.getvalue())
            self.assertIn("'right': 2", out.getvalue())
            results = [json.loads(row) for row in report.read_text().splitlines()]
            self.assertCountEqual([row["program"] for row in results], [str(self.program), str(extra)])
            self.assertTrue(all(row["counts"] == {"right": 1} and row["seed"] == 1 for row in results))
            return samples, results

        self.assertEqual(replay(1), replay(2))


if __name__ == "__main__":
    unittest.main()
