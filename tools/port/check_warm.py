"""Asks images that keep a checker about random edits, and compares each result that they give with a full check.

python3 -B tools/port/check_warm.py DIRECTORY-OF-BUILD PROGRAMS... [--edits N] [--seed N] [--against BUILD]

A program is a directory with a tsconfig.json. The programs are checked at the same time, so none may read files of
another. Every edit stays until one of its file cannot be answered. Files are restored at the end.
check_edits.py tests the same through ts-goose, but most of its edits are not for this image.
"""

import argparse
import random
import re
import subprocess
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory

from check_edits import INSIDE, WORDS, sources

GRANTS = "--allow-files / --allow-fork --allow-env FORCE_COLOR --allow-env NO_COLOR --allow-env TERM --output-limit 64000000000 --".split()
NAME = re.compile(r"(?<![\w.$'\"])[a-zA-Z_$][\w$]*")
MORE = ["String(1);", "await Promise.resolve();", "const list = []; list.push(1); list.push('');", "[].push();", "((): never => { throw 1; })();", "function stop(): never { throw 1; } stop();",
        "if (Math.random() > 2) return { a: 1, b: [2], c: () => '' };", "const nested = () => { return { a: 1 }; }; nested().a;", "for (const each of []) { void each; }", "var hoisted = 1;", "this;", "arguments;", "await 1;", "yield 1;", "label: while (true) { break label; }",
        "const { a, ...rest } = { a: 1, b: 2 };", "class Inner { x = 1; m() { return this.x; } }", "enum E { A, B }", "switch (1 as number) { case 1: break; default: }",
        "try { void 0; } catch (error) { throw error; }", "const f = async <T,>(x: T) => { return x; };", "let later; later = 1; later.toFixed();", "return;",
        "globalThis.name = '';", "Object.assign({}, { a: 1 });", "import('./missing');", "const local = 1; { const local = ''; void local; }",
        "function assertIt(x: unknown): asserts x is string {} let u: unknown; assertIt(u); u.length;", "delete ({} as { a?: 1 }).a;", "while (true) {}", "using x = null;",
        "const evolving = []; evolving.push(1); evolving;", "const self = () => self;", "new.target;", "super.x;", "debugger;", "import.meta;", "import.meta.url;", "type Deep = { [K in 'a' | 'b']: K };"]


def edit(chance, text):
    lines = text.split("\n")
    kind = chance.choice(["inside", "inside", "more", "more", "word", "name", "name", "drop line", "copy line", "move line"])
    inner = [i for i, line in enumerate(lines) if line.startswith("  ") and line.strip()]
    if not inner:
        return text
    at = chance.choice(inner)
    if kind in ("inside", "more"):
        places = [i for i in inner if lines[i].rstrip().endswith((";", "{"))]
        if places:
            lines.insert(chance.choice(places) + 1, chance.choice(INSIDE if kind == "inside" else MORE))
    elif kind == "word":
        found = [pair for pair in WORDS if pair[0] in lines[at]]
        if found:
            lines[at] = lines[at].replace(*chance.choice(found), 1)
    elif kind == "name":
        found = list(NAME.finditer(lines[at]))
        if found:
            place = chance.choice(found)
            lines[at] = lines[at][:place.start()] + chance.choice(NAME.findall(text)) + lines[at][place.end():]
    elif kind == "drop line":
        del lines[at]
    elif kind == "copy line":
        lines.insert(at, lines[at])
    else:
        line = lines.pop(at)
        lines.insert(at + chance.choice([-2, -1, 1, 2]), line)
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("build", type=Path)
    parser.add_argument("programs", type=Path, nargs="+")
    parser.add_argument("--edits", type=int, default=100)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--against", type=Path, help="the build for full checks, by default the same")
    parser.add_argument("--arguments", default="-p tsconfig.json --noEmit --pretty false")
    parser.add_argument("--keep", action="store_true", help="save the files of a wrong result next to the program")
    args = parser.parse_args()
    compiler = str(args.build.resolve() / "ts-goose")
    reference = str((args.against or args.build).resolve() / "ts-goose")

    def check(program):
        chance = random.Random(f"{args.seed} {program}")
        counts, wrong, times = Counter(), [], []
        program = program.resolve()

        def run(*command):
            result = subprocess.run([*command, *args.arguments.split()], cwd=program, capture_output=True, timeout=300)
            return result.returncode, result.stdout.decode(errors="replace"), result.stderr.decode(errors="replace")

        with TemporaryDirectory(prefix="warm") as cache:
            run(compiler, "--check-cache", cache)
            start = time.monotonic()
            while not (found := [path for path in Path(cache).glob("*.warm") if path.stat().st_size]):
                # A number is the mark of a process that makes one.
                if time.monotonic() - start > 0.3 and not any(path.read_text().isdigit() for path in Path(cache).glob("*.state")):
                    break
                time.sleep(0.02)
            if not found:
                return program, Counter({"no image": 1}), wrong, times
            image = [str(found[0]), *GRANTS, "--check-cache", cache, "--check-image", str(found[0])[:-len(".warm")]]
            files = [path for path in sources(program) if path.suffix in (".ts", ".tsx") and not path.name.endswith(".d.ts")]
            if not files:
                return program, Counter({"no files": 1}), wrong, times
            original = {}
            try:
                for _ in range(args.edits):
                    # Often the same file again: its functions then differ from the image in several places.
                    path = chance.choice(list(original)) if original and chance.random() < 0.3 else chance.choice(files)
                    before = path.read_bytes()
                    text = edit(chance, before.decode(errors="surrogateescape")).encode(errors="surrogateescape")
                    if text == before:
                        continue
                    path.write_bytes(text)
                    start = time.perf_counter()
                    result = run(*image)
                    if result[0] == 124:
                        counts["refused"] += 1
                        path.write_bytes(before)
                        continue
                    times.append(time.perf_counter() - start)
                    result = (result[0] - 100, *result[1:])  # as the script does
                    counts["answered"] += 1
                    original.setdefault(path, before)
                    expected = run(reference)
                    if result != expected:
                        counts["wrong"] += 1
                        wrong.append((str(path), result, expected))
                        if args.keep:
                            Path(f"{program}/wrong{counts['wrong']}.txt").write_bytes(before + b"\n=======\n" + text)
                    if result != expected or len(original) > 8:
                        for other, data in original.items():
                            other.write_bytes(data)
                        original.clear()
            finally:
                for path, data in original.items():
                    path.write_bytes(data)
        return program, counts, wrong, times

    total = Counter()
    with ThreadPoolExecutor(args.jobs) as pool:
        for program, counts, wrong, times in pool.map(check, args.programs):
            total += counts
            for path, result, expected in wrong:
                print(f"{path}: found {result}, expected {expected}"[:3000])
            if len(args.programs) < 10:
                middle = f", median {sorted(times)[len(times) // 2] * 1000:.0f} ms" if times else ""
                print(program, dict(counts), middle, flush=True)
    print(dict(total))
    return 1 if total["wrong"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
