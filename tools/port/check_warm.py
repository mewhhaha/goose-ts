"""Asks images that keep a checker about random edits, and compares each result that they give with a full check.

python3 -B tools/port/check_warm.py DIRECTORY-OF-BUILD PROGRAMS... [--edits N] [--seed N] [--against BUILD]

A program is a directory with a tsconfig.json. The programs are checked at the same time, so none may read files of
another. A refused edit is undone. Accepted edits accumulate until a reset. Files are restored at the end.
A missing image fails the run. Use --allow-missing for mixed corpora with ineligible programs.
--min-answers counts actual responses across the run. --keep saves the cumulative edit and raw results.
check_edits.py tests the same through ts-goose, but most of its edits are not for this image.
"""

import argparse
import difflib
import json
import math
import os
import random
import re
import subprocess
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory, mkdtemp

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

# Statements between others. The last ones do not parse or change what the file is.
TOP = ["export const added = 1;", "const added: number = '';", "export type Added = { a: string };", "export interface Added { a: number }", "export function added(a: string) { return [a]; }",
       "export class Added { private a = 1; get b() { return this.a; } }", "enum Added { A = 1, B }", "export namespace Added { export const a = 1; }", "declare global { interface Window { added: string } }",
       "declare global { interface Array<T> { added: T } }", "const { a: added, ...others } = { a: 1, b: '' };", "var added = 1; var added = 2;", "function added(): void; function added(a?: number) {}", "added();",
       "export { added }; const added = '';", "// @ts-expect-error", "// @ts-ignore", "export default 1;", "type String = number;", "const Promise = 1;", "if (Math.random() > 2) { throw 1; }",
       "throw 1;", "let later: string; later;", "export let grows = []; grows.push(1);", "import * as everything from './index';", "import { nothing } from './nothing';", "const a = ;", "function (", "}", "/*"]


def edit(chance, text, siblings):
    lines = text.split("\n")
    kind = chance.choice(["inside", "more", "more", "word", "name", "name", "drop line", "copy line", "move line", "top", "top", "any name", "any name", "drop any line", "export", "member", "parameter", "import", "import", "drop import"])
    if kind == "import":
        other = chance.choice(siblings)
        names = re.findall(r"^export (?:const|let|function|class|interface|type|enum) (\w+)", other.read_text(errors="replace"), re.M) or ["nothing"]
        line = f"import {{ {chance.choice(names)} }} from './{other.name.rpartition('.')[0]}';"
        return "\n".join([line, *lines]) if chance.random() < 0.7 else "\n".join([*lines, line])
    if kind == "drop import":
        places = [i for i, line in enumerate(lines) if line.startswith("import ") and line.endswith(";")]
        if places:
            del lines[chance.choice(places)]
        return "\n".join(lines)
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
    elif kind == "top":
        places = [i for i, line in enumerate(lines) if line[:1].isalpha() and not line.startswith(("else", "catch"))]
        if places:
            lines.insert(chance.choice(places), chance.choice(TOP))
    elif kind == "any name":
        found = list(NAME.finditer(text))
        place = chance.choice(found)
        return text[:place.start()] + chance.choice(found).group() + text[place.end():]
    elif kind == "drop any line":
        del lines[chance.randrange(len(lines))]
    elif kind == "export":
        places = [i for i, line in enumerate(lines) if re.match(r"(export )?(const|function|type|interface|class) ", line)]
        if places:
            at = chance.choice(places)
            lines[at] = lines[at][7:] if lines[at].startswith("export ") else "export " + lines[at]
    elif kind == "member":
        places = [i for i, line in enumerate(lines) if re.search(r"\b(interface|class|type)\b.*{$|^(export )?const \w+ = {$", line)]
        if places:
            at = chance.choice(places)
            literal = " const " in " " + lines[at]
            lines.insert(at + 1, "  added: 1," if literal else chance.choice(["  added: string;", "  added?: number;", "  [added: string]: unknown;"]))
    elif kind == "parameter":
        found = list(re.finditer(r"(function \w+|const \w+ = (async )?)\(", text))
        if found:
            at = chance.choice(found).end()
            return text[:at] + chance.choice(["added?: string", "added: string, ", "{ added }: { added: 1 }, "]) + text[at:]
    elif kind == "drop line":
        del lines[at]
    elif kind == "copy line":
        lines.insert(at, lines[at])
    else:
        line = lines.pop(at)
        lines.insert(at + chance.choice([-2, -1, 1, 2]), line)
    return "\n".join(lines)


def wait_image(cache, timeout):
    """Return a usable executable or the last observed writer state. Empty placeholders are normal."""
    start = time.monotonic()
    while True:
        # Sample state first so that a ready mark cannot race a previous
        # observation of the empty placeholder.
        states = [p.read_text(errors="replace").strip() for p in cache.glob("*.state")]
        for path in cache.glob("*.warm"):
            if path.is_file() and path.stat().st_size and os.access(path, os.X_OK):
                return path, ""
        elapsed = time.monotonic() - start
        # The keeper acknowledges startup before writing its mark. Once marked,
        # clearing it is terminal. A crashed keeper may leave its number forever.
        writing = any(state.isdigit() for state in states)
        if elapsed >= timeout:
            return None, f"timeout after {timeout:g}s, states={states!r}"
        if not writing and (elapsed >= 0.3 or any(s.startswith("none: ") for s in states)):
            return None, f"states={states!r}"
        time.sleep(min(0.02, timeout - elapsed))


def save_case(directory, program, seed, attempt, arguments, original, result, expected):
    directory.mkdir(parents=True, exist_ok=True)
    root = Path(mkdtemp(dir=directory, prefix=f"{program.name}-{seed}-{attempt}-"))
    for path, before in original.items():
        for phase, data in (("before", before), ("after", path.read_bytes())):
            target = root / phase / path.relative_to(program)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
    details = dict(program=str(program), seed=seed, attempt=attempt, arguments=arguments)
    for name, (code, out, err) in (("warm", result), ("full", expected)):
        details[name] = code
        (root / f"{name}.stdout").write_bytes(out)
        (root / f"{name}.stderr").write_bytes(err)
    (root / "case.json").write_text(json.dumps(details, indent=2) + "\n")
    print(f"saved {root}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("build", type=Path)
    parser.add_argument("programs", type=Path, nargs="+")
    parser.add_argument("--edits", type=int, default=100)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--against", type=Path, help="the build for full checks, by default the same")
    parser.add_argument("--arguments", default="-p tsconfig.json --noEmit --pretty false")
    parser.add_argument("--keep", type=Path, metavar="DIRECTORY", help="save the changed files of every wrong result")
    parser.add_argument("--allow-missing", action="store_true", help="permit programs without images (mixed corpus)")
    parser.add_argument("--image-timeout", type=float, default=120, help="maximum seconds for the background writer")
    parser.add_argument("--min-answers", type=int, default=0, help="fail below this many direct warm answers in total")
    args = parser.parse_args()
    if not math.isfinite(args.image_timeout) or args.image_timeout <= 0 or args.min_answers < 0:
        parser.error("need a positive finite timeout and a nonnegative minimum")
    if len(set(p.resolve() for p in args.programs)) != len(args.programs):
        parser.error("programs must be distinct")
    compiler = str(args.build.resolve() / "ts-goose")
    reference = str((args.against or args.build).resolve() / "ts-goose")

    def check(program):
        chance = random.Random(f"{args.seed} {program}")
        counts, wrong, times = Counter(), [], []
        program = program.resolve()

        def run(*command):
            result = subprocess.run([*command, *args.arguments.split()], cwd=program, capture_output=True, timeout=300)
            return result.returncode, result.stdout, result.stderr

        with TemporaryDirectory(prefix="warm", ignore_cleanup_errors=True) as cache:
            initial = run(compiler, "--check-cache", cache)
            if initial[0] not in (0, 1, 2):
                print(f"{program}: cache setup exit {initial[0]}, stderr={initial[2][:400]!r}", flush=True)
                return program, Counter({"fault": 1}), wrong, times
            warm, reason = wait_image(Path(cache), args.image_timeout)
            if warm is None:
                print(f"{program}: no image, {reason}, setup exit {initial[0]}, stderr={initial[2][:400]!r}", flush=True)
                return program, Counter({"timeout" if reason.startswith("timeout") else "no image": 1}), wrong, times
            image = [str(warm), *GRANTS, "--check-cache", cache, "--check-image", str(warm.with_suffix(""))]
            files = [path for path in sources(program) if path.suffix in (".ts", ".tsx") and not path.name.endswith(".d.ts")]
            if not files:
                return program, Counter({"no files": 1}), wrong, times
            original = {}
            try:
                for attempt in range(1, args.edits + 1):
                    # Often the same file again: its functions then differ from the image in several places.
                    path = chance.choice(list(original)) if original and chance.random() < 0.3 else chance.choice(files)
                    before = path.read_bytes()
                    siblings = [other for other in files if other.parent == path.parent]
                    text = edit(chance, before.decode(errors="surrogateescape"), siblings).encode(errors="surrogateescape")
                    if text == before:
                        continue
                    first = path not in original
                    original.setdefault(path, before)  # also restore on write errors and subprocess timeouts
                    path.write_bytes(text)
                    start = time.perf_counter()
                    raw = run(*image)
                    if raw[0] in (123, 124):
                        counts["full fallback" if raw[0] == 123 else "refused"] += 1
                        path.write_bytes(before)
                        if first:
                            del original[path]
                        continue
                    elapsed = time.perf_counter() - start
                    expected = run(reference)
                    result = raw
                    if raw[0] not in (100, 101, 102) or expected[0] not in (0, 1, 2):
                        counts["fault"] += 1
                    else:
                        times.append(elapsed)
                        counts["answered"] += 1
                        result = (raw[0] - 100, *raw[1:])
                        if result == expected:
                            if len(original) <= 8:
                                continue
                        else:
                            counts["wrong"] += 1
                    if result != expected or raw[0] not in (100, 101, 102):
                        wrong.append((f"{path} (seed {args.seed}, attempt {attempt})", result, expected))
                        if args.keep:
                            save_case(args.keep, program, args.seed, attempt, args.arguments, original, raw, expected)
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
                print(f"{path}: exit code {result[0]}, expected {expected[0]}")
                for stream, old, new in zip(("stdout", "stderr"), expected[1:], result[1:]):
                    diff = difflib.unified_diff(old.decode(errors="backslashreplace").split("\n"),
                                                new.decode(errors="backslashreplace").split("\n"),
                                                "full " + stream, "warm " + stream, lineterm="", n=0)
                    if old != new:
                        print("\n".join(list(diff)[:12]))
            if len(args.programs) < 10:
                middle = f", median {sorted(times)[len(times) // 2] * 1000:.0f} ms" if times else ""
                print(program, dict(counts), middle, flush=True)
    print(dict(total))
    if total["answered"] < args.min_answers:
        print(f"needed {args.min_answers} warm answers, got {total['answered']}")
        return 1
    return int(bool(total["wrong"] or total["fault"] or total["timeout"] or
                    (total["no image"] and not args.allow_missing)))


if __name__ == "__main__":
    raise SystemExit(main())
