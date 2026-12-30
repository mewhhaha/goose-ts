"""Edits programs at random and compares a check that starts from a kept program with a full check.

python3 -B tools/port/check_edits.py DIRECTORY-OF-BUILD PROGRAMS... [--edits N] [--seed N] [--jobs N]

A program is a directory with a tsconfig.json. It is copied first, except with --in-place, which restores every file.
With --against DIRECTORY, the full check is also compared with one of that build, to find faults of the parallel checker.
"""

import argparse
import json
import os
import random
import shutil
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import mkdtemp

LINES = ["export const added = 1;", "const wrong: string = 1;", "export type Added = { a: string };", "declare global { interface Array<T> { added: T } }",
         "export {};", "let unused;", "export default 1;", "import * as itself from './missing';", "(", "/* open", "",
         "declare module 'elsewhere' { export const a: number }", "export function added2(a: number) { return { a, b: [a] }; }"]
INSIDE = ["const added = 1;", "console.log(1);", "return null!;", "return undefined;", "if (Math.random() > 2) return 1;", "throw new Error();",
          "void 0;", "let other: string | number = 1;", "function helper() { return 1; }", "const wrong: string = 1;", "type Local = string;"]
WORDS = [("string", "number"), ("number", "string"), ("export ", ""), ("const ", "let "), ("?", ""), ("extends ", "implements "),
         ("readonly ", ""), ("private ", "public "), ("public ", "private "), ("1", "'1'"), ("class ", "interface "), (": ", ": any | "),
         ("import ", "import type "), ("async ", ""), ("null", "undefined"), ("{", "{ added: 1,"), (";", ";\n"),
         ("return ", "return null ?? "), ("string", "any"), ("= ", "= null! || ")]


def sources(directory):
    result = []
    for parent, folders, names in os.walk(directory):
        folders[:] = [name for name in folders if name not in ("node_modules", "dist", ".git")]
        result += [Path(parent, name) for name in names if name.endswith((".ts", ".tsx", ".mts", ".cts", ".js", ".jsx", ".json")) and name != "tsconfig.json"]
    return sorted(result)


def edit(chance, files, allowed):
    """Changes one of some files, or adds one if its path is allowed, and returns what it did."""
    path = chance.choice(files)
    text = path.read_bytes().decode(errors="surrogateescape")
    kind = chance.choice(["append", "append", "prepend", "word", "word", "word", "word", "inside", "inside", "inside", "drop line", "copy line", "remove", "swap", "add file"])
    lines = text.split("\n")
    at = chance.randrange(len(lines))
    if kind == "append":
        text += "\n" + chance.choice(LINES)
    elif kind == "prepend":
        text = chance.choice(LINES) + "\n" + text
    elif kind == "word":
        found = [pair for pair in WORDS if pair[0] in text]
        if not found:
            return "nothing"
        old, new = chance.choice(found)
        parts = text.split(old)
        at = chance.randrange(1, len(parts))
        text = old.join(parts[:at]) + new + old.join(parts[at:])
        kind = f"{old!r} to {new!r} at {at}"
    elif kind == "inside":
        # After a line that ends a statement or begins a block, which is in a function more often than not.
        places = [i for i, line in enumerate(lines) if line.startswith(" ") and line.rstrip().endswith((";", "{"))]
        if not places:
            return "nothing"
        lines.insert(chance.choice(places) + 1, chance.choice(INSIDE))
        text = "\n".join(lines)
    elif kind == "drop line":
        del lines[at]
        text = "\n".join(lines)
    elif kind == "copy line":
        lines.insert(at, lines[at])
        text = "\n".join(lines)
    elif kind == "remove":
        path.unlink()
        return f"remove {path}"
    elif kind == "swap":
        other = chance.choice(files)
        first, second = path.read_bytes(), other.read_bytes()
        path.write_bytes(second)
        other.write_bytes(first)
        return f"swap {path} {other}"
    else:
        path = path.parent / chance.choice(["missing.ts", "elsewhere.ts", "added.d.ts", "index.ts"])
        if not allowed(path):
            return "nothing"
        text = "export const a = 1;\nexport default a;\n"
    path.write_bytes(text.encode(errors="surrogateescape"))
    return f"{kind} {path}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("programs", type=Path, nargs="+")
    parser.add_argument("--edits", type=int, default=1)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--wait", type=float, default=1, help="seconds to wait for the first image")
    parser.add_argument("--in-place", action="store_true")
    parser.add_argument("--against", type=Path, help="another build, whose full checks must be the same")
    parser.add_argument("--only", help="edit only files whose path contains this")
    parser.add_argument("--arguments", default="-p tsconfig.json --noEmit --pretty false")
    args = parser.parse_args()
    compiler = str(args.build.resolve() / "ts-goose")

    def run(directory, *more, compiler=compiler):
        try:
            result = subprocess.run([compiler, *more, *args.arguments.split()], cwd=directory, capture_output=True, timeout=300)
        except subprocess.TimeoutExpired as e:
            return None, e.stdout or b"", e.stderr or b"timeout"
        return result.returncode, result.stdout, result.stderr

    def allowed(path):
        return not args.only or args.only in str(path)

    def check(program):
        chance = random.Random(f"{args.seed} {program.name}")
        scratch = Path(mkdtemp(prefix="edits"))
        cache = scratch / "cache"
        directory = program.resolve()
        if not args.in_place:
            directory = scratch / "program"
            shutil.copytree(program, directory, symlinks=True)
            for path in sources(directory):
                if path.is_symlink() and path.is_file():
                    # An edit must not reach the original.
                    data = path.read_bytes()
                    path.unlink()
                    path.write_bytes(data)
        history, images = [], 0
        saved = {path: path.read_bytes() for path in sources(directory)} if args.in_place else {}
        try:
            kept, full = run(directory, "--check-cache", cache), run(directory)
            if full[0] not in (0, 1, 2) or kept != full:
                return "first run", program, history, images, kept, full
            # The image is written after the check ended. Not every program gets one.
            deadline = time.monotonic() + args.wait
            while not any(cache.glob("*.image")) and time.monotonic() < deadline:
                time.sleep(0.01)
            for _ in range(args.edits):
                files = [path for path in sources(directory) if allowed(path)]
                if not files:
                    break
                images += any(path.is_file() and os.access(path, os.X_OK) and path.stat().st_size
                              for path in cache.glob("*.image"))
                before = {path: path.read_bytes() for path in sources(directory)}
                if len(history) % 2:
                    # Now and then a person waits until there is an image with a checker, too.
                    deadline = time.monotonic() + 20
                    while any(path.read_text().isdigit() for path in cache.glob("*.state")) and time.monotonic() < deadline:
                        time.sleep(0.01)
                history.append(edit(chance, files, allowed))
                kept, full = run(directory, "--check-cache", cache), run(directory)
                other = run(directory, compiler=str(args.against.resolve() / "ts-goose")) if args.against else full
                if full[0] not in (0, 1, 2) or kept != full or full != other:
                    return "different", program, history, images, kept, full, other
                if b"error TS1" in full[1]:
                    # After a syntax error, nothing else is checked. Later edits start from the program before it.
                    for path in sources(directory):
                        if path not in before:
                            path.unlink()
                    for path, data in before.items():
                        if not path.exists() or path.read_bytes() != data:
                            path.write_bytes(data)
            return "same", program, history, images
        finally:
            if args.in_place:
                for path in sources(directory):
                    if path not in saved:
                        path.unlink()
                for path, data in saved.items():
                    if not path.exists() or path.read_bytes() != data:
                        path.write_bytes(data)
            shutil.rmtree(scratch, ignore_errors=True)

    counts, images = {}, 0
    with ThreadPoolExecutor(args.jobs) as pool:
        for status, program, history, used, *outputs in pool.map(check, args.programs):
            counts[status] = counts.get(status, 0) + 1
            images += used
            if status != "same":
                print(json.dumps({"status": status, "program": str(program), "edits": history, "outputs": outputs},
                                 default=lambda b: b.decode(errors="backslashreplace")), flush=True)
    print(counts, "edits with an image present:", images)
    return 0 if set(counts) <= {"same"} else 1


if __name__ == "__main__":
    raise SystemExit(main())
