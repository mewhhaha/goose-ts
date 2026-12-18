"""Verify the project parse cache with a built standalone x64 candidate."""

import argparse
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def snapshot(directory):
    return {file.name: (file.stat().st_ino, file.stat().st_mtime_ns)
            for file in directory.glob("*.ast")}


def check_parse_cache(binary):
    with TemporaryDirectory() as temporary:
        root = Path(temporary)
        cache = root / "parse-cache"
        (root / "tsconfig.json").write_text(
            '{"compilerOptions":{"target":"ES2022","module":"ESNext","strict":true},'
            '"files":["main.ts"]}'
        )
        (root / "main.ts").write_text(
            'import { value } from "./dependency";\nexport const result: number = value;\n'
        )
        dependency = root / "dependency.ts"
        dependency.write_text("export const value: number = 1;\n")

        def run(use_cache=True, mode=None):
            args = [binary, "--allow-files", root, "--allow-files", binary.parent,
                    "--", *([mode] if mode else []), "-p", "tsconfig.json", "--noEmit", "--pretty", "false"]
            if use_cache:
                args.extend(["--parse-cache", cache])
            result = subprocess.run(args, cwd=root, capture_output=True)
            return result.returncode, result.stdout, result.stderr

        clean = run()
        assert clean == (0, b"", b""), clean
        first = snapshot(cache)
        assert len(first) == 2, first
        assert run() == clean and snapshot(cache) == first

        dependency.write_text('export const value: string = "wrong";\n')
        changed = run()
        assert changed[0] == 2 and b"TS2322" in changed[1], changed
        assert changed == run(use_cache=False)
        second = snapshot(cache)
        assert first.keys() == second.keys()
        rewritten = [name for name in first if first[name] != second[name]]
        assert len(rewritten) == 1, rewritten

        damaged = cache / rewritten[0]
        data = damaged.read_bytes()
        corrupted = data[:-1] + bytes([data[-1] ^ 0xff])
        damaged.write_bytes(corrupted)
        assert run() == changed
        assert damaged.read_bytes() != corrupted

        # A cached tree is shared by the two modes. A parse with diagnostics
        # must never replace it with an incomplete tree or lose its errors.
        restored = snapshot(cache)
        assert run(mode="--typescript") == changed == run(mode="--ts-rust")
        assert changed[2] == b""
        assert snapshot(cache) == restored
        for source, code in [
            ("export const value = [1 2 3];", b"TS1005"),
            ("export const value = ;", b"TS1109"),
            ("export const value = { get count() {} };", b"TS2378"),
        ]:
            dependency.write_text(source)
            for mode in (None, "--typescript", "--ts-rust"):
                result = run(mode=mode)
                assert result[0] == 2 and code in result[1], result
                assert result == run(use_cache=False, mode=mode)
                assert snapshot(cache) == restored
        dependency.write_text("export const value: number = 1;\n")
        assert run(mode="--typescript") == clean == run(mode="--ts-rust")
        assert run() == clean


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    arguments = parser.parse_args()
    check_parse_cache(arguments.candidate.resolve(strict=True))
    print("Parse cache reuse, dependency invalidation, and damaged entries verified.")
