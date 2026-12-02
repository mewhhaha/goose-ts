from pathlib import Path
from subprocess import CompletedProcess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from oracle_cache import Oracle


class OracleCacheTest(unittest.TestCase):
    def test_replays_reference_output_and_invalidates_changed_inputs(self):
        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            lib = root / "lib"
            lib.mkdir()
            executable = lib / "tsc"
            executable.write_bytes(b"reference v1")
            declarations = lib / "lib.d.ts"
            declarations.write_bytes(b"declarations v1")
            cache = root / "oracle.sqlite3"

            def compile_fixture(arguments, directory):
                (directory / "stale.js").unlink()
                target = directory / "out"
                target.mkdir()
                (target / "input.js").write_bytes(b"compiled")
                return CompletedProcess(arguments, 1, b"stdout", b"diagnostic")

            def observe(arguments=("--emit",), source=b"first"):
                with TemporaryDirectory(dir=root) as fixture, Oracle(executable, cache) as oracle:
                    directory = Path(fixture)
                    (directory / "input.ts").write_bytes(source)
                    (directory / "stale.js").write_bytes(b"stale")
                    with patch.object(oracle, "run", side_effect=compile_fixture) as run:
                        self.assertEqual(
                            oracle.observe(arguments, directory), (1, b"stdout", b"diagnostic")
                        )
                    self.assertEqual((directory / "out/input.js").read_bytes(), b"compiled")
                    self.assertFalse((directory / "stale.js").exists())
                    return run.call_count

            with patch("oracle_cache.native_oracle", return_value=executable):
                self.assertEqual(observe(), 1)
                self.assertEqual(observe(), 0)
                self.assertEqual(observe(arguments=("--different-flag",)), 1)
                self.assertEqual(observe(source=b"changed fixture"), 1)
                declarations.write_bytes(b"declarations v2")
                self.assertEqual(observe(), 1)
                self.assertEqual(observe(), 0)
                executable.write_bytes(b"reference v2")
                self.assertEqual(observe(), 1)

    def test_runs_fresh_when_diagnostic_includes_the_fixture_path(self):
        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            executable = root / "lib/tsc"
            executable.parent.mkdir()
            executable.write_bytes(b"reference")
            with patch("oracle_cache.native_oracle", return_value=executable):
                with Oracle(executable, root / "oracle.sqlite3") as oracle:
                    for _ in range(2):
                        with TemporaryDirectory(dir=root) as fixture:
                            diagnostic = f"{fixture}/input.ts: error".encode()
                            result = CompletedProcess([], 1, b"", diagnostic)
                            with patch.object(oracle, "run", return_value=result) as run:
                                self.assertEqual(oracle.observe([], Path(fixture)),
                                                 (1, b"", diagnostic))
                                run.assert_called_once()


if __name__ == "__main__":
    unittest.main()
