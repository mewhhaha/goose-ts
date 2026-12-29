"""Run with NODE=/path/to/node python3 -B tools/port/test_v8.py on Linux."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import conform


def writer(stream):
    """A small module that writes 128 KiB from memory to a host stream."""
    def section(tag, data):
        return bytes([tag, len(data)]) + data

    name = b"gs_os_write_" + stream
    return b"".join([
        b"\0asm\1\0\0\0",
        section(1, b"\2\x60\2\x7f\x7f\0\x60\0\0"),  # write(i32, i32), start()
        section(2, b"\1\3env" + bytes([len(name)]) + name + b"\0\0"),
        section(3, b"\1\1"),
        section(5, b"\1\1\2\2"),
        section(7, b"\2\6memory\2\0\6_start\0\1"),
        # Write the two pages, then change byte zero to '!'. Reusing the
        # memory across checks would make the second output start '!tart'.
        section(10, b"\1\x11\0\x41\0\x41\x80\x80\x08\x10\0\x41\0\x41\x21\x3a\0\0\x0b"),
        section(11, b"\1\0\x41\0\x0b\5start"),
    ])


class Batch(unittest.TestCase):
    def test_fresh_instances_and_message_boundaries(self):
        launcher = Path(__file__).resolve().with_name("v8.mjs")
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory).resolve() / "write.wasm"
            other = path.parent / "other case"
            other.mkdir()
            directories = [str(path.parent), str(other), str(path.parent)]
            for stream in (b"stdout", b"stderr"):
                with self.subTest(stream=stream):
                    path.write_bytes(writer(stream))
                    command = [os.environ.get("NODE", "node"), launcher, path]
                    replies = list(conform.check_many(command, directories))
                    data = b"start" + bytes(131072 - 5)
                    reply = (0, data, b"") if stream == b"stdout" else (0, b"", data)
                    self.assertEqual(replies, [reply]*3)

    def test_index_must_account_for_every_byte_and_exit_code(self):
        command = ["node", Path("v8.mjs"), "checker.wasm"]

        def replies(index):
            def invoke(argv, *, stdout, stderr, **kwargs):
                stdout.write(b"ab")
                stderr.write(b"c")
                argv[3].write_text(json.dumps(index))
                return subprocess.CompletedProcess(argv, 0)

            with patch.object(conform.subprocess, "run", invoke):
                return list(conform.check_many(command, ["a", "b"]))

        first = ["a", 2, 2, 0]
        self.assertEqual(replies([first, ["b", 1, 2, 1]]), [(2, b"ab", b""), (1, b"", b"c")])
        for last in [["a", 0, 2, 1], ["b", 0, 1, 1], ["b", 0, 2, 2], ["b", 0, 2, 0]]:
            with self.subTest(last=last), self.assertRaises(ValueError):
                replies([first, last])
        with self.assertRaises(ValueError):
            replies([first])


@unittest.skipUnless(sys.platform == "linux", "requires Linux pipe sizing")
class Pipes(unittest.TestCase):
    def test_partial_writes(self):
        launcher = Path(__file__).with_name("v8.mjs")
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "write.wasm"
            for fd, stream in [(1, b"stdout"), (2, b"stderr")]:
                with self.subTest(stream=stream):
                    path.write_bytes(writer(stream))
                    result = subprocess.run(
                        [os.environ.get("NODE", "node"), launcher, path],
                        preexec_fn=lambda: os.set_blocking(fd, False),
                        capture_output=True, pipesize=4096, timeout=30,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr[-700:])
                    data = b"start" + bytes(131072 - 5)
                    self.assertEqual(result.stdout, data if fd == 1 else b"")
                    self.assertEqual(result.stderr, data if fd == 2 else b"")


if __name__ == "__main__":
    unittest.main()
