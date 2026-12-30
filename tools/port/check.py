#!/usr/bin/env python3
"""Check that translated Go programs print what the originals print.

  python3 check.py                          every program in testdata
  python3 check.py structs maps             the named ones
  python3 check.py --parser TREE FILE...    the TypeScript parser in a tree written by upstream/derive.py, on these files

goosew and wtime-aot come from PATH. The output stays in --work so a failure can be inspected.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def build(port, module, package, out):
    """Translate a package and compile it to a native program. Returns the program or an error."""
    shutil.rmtree(out, ignore_errors=True)
    steps = [
        [port, "-C", module, "-o", out, package],
        ["goosew", out / "main.goose", "--target", "wasm-direct", "-O2", "--wasm-memory64", "--wasm-sparse-stacks",
         "--wasm-stack-reserve", "16G", "--wasm-word-views", "--wasm-bundled-host",
         "-o", out / "main.wasm"],
        ["wtime-aot", out / "main.wasm", "-o", out / "main", "--backend", "x64", "--whole-program", "--optimize",
         "--unsafe-no-memory-checks"],
    ]
    for step in steps:
        done = subprocess.run([str(a) for a in step], capture_output=True, text=True)
        if done.returncode:
            lines = [l for l in (done.stdout + done.stderr).splitlines() if "warning" not in l]
            return None, f"{Path(str(step[0])).name} failed\n" + "\n".join(lines[:20])
    return out / "main", ""


def output(command):
    done = subprocess.run([str(a) for a in command], capture_output=True, timeout=120)
    return done.returncode, done.stdout, done.stderr.decode(errors="replace")[-300:]


def native(program, *args):
    return output([program, "--allow-files", "/", "--output-limit", "4000000000", "--", *args])


def compare(name, port, module, package, work, args=()):
    binary = work / f"{name}-go"
    subprocess.run(["go", "build", "-o", binary, package], cwd=module, check=True)
    program, error = build(port, module, package, work / name)
    if error:
        return f"{name}: {error}"
    want, got = output([binary, *args]), native(program, *args)
    if want[:2] == got[:2]:
        return ""
    for n, (a, b) in enumerate(zip(want[1].splitlines(), got[1].splitlines()), 1):
        if a != b:
            return f"{name}: line {n}\n  go    {a.decode(errors='replace')}\n  goose {b.decode(errors='replace')}"
    return f"{name}: exit {want[0]} and {got[0]}, {len(want[1])} and {len(got[1])} bytes {got[2]}"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("names", nargs="*")
    parser.add_argument("--parser", metavar="TREE", type=Path)
    parser.add_argument("--work", type=Path)
    options = parser.parse_args()
    # go build runs in HERE, while the translator runs in the caller's directory.
    work = options.work.resolve() if options.work else Path(tempfile.mkdtemp(prefix="port-"))
    work.mkdir(parents=True, exist_ok=True)
    port = work / "port"
    subprocess.run(["go", "build", "-o", port, "."], cwd=HERE, check=True)
    if options.parser:
        command = options.parser / "cmd/parsedump"
        command.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(HERE / "parsedump/main.go.txt", command / "main.go")
        failures = [compare("parsedump", port, options.parser, "./cmd/parsedump", work, [str(Path(n).resolve()) for n in options.names])]
        total = len(options.names)
    else:
        names = options.names or sorted(p.stem for p in (HERE / "testdata").glob("*.go"))
        total = len(names)
        with ThreadPoolExecutor(3) as pool:
            failures = list(pool.map(lambda n: compare(n, port, HERE, f"./testdata/{n}.go", work), names))
    failures = [f for f in failures if f]
    for f in failures:
        print(f)
    print(f"{total - len(failures)} of {total} match" if not options.parser else ("the trees match" if not failures else f"the trees differ, see {work}"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
