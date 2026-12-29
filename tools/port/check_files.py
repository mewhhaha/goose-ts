"""Adds, removes, renames and reorders files of small programs at random, and compares the image with a checker to a full check.

python3 -B tools/port/check_files.py BUILD PROGRAMS... [--edits N] [--seed N] [--jobs N] [--seconds N] [--reference BUILD] [--keep DIRECTORY] [--report FILE]

PROGRAMS are directories with a tsconfig.json. check_warm.py edits the text of files instead.
"""

import argparse
import collections
import json
import os
import random
import re
import shutil
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import nullcontext
from pathlib import Path
from tempfile import TemporaryDirectory, mkdtemp

from check_warm import GRANTS, wait_image

ARGUMENTS = ["-p", "tsconfig.json", "--noEmit", "--pretty", "false"]
IMPORT = re.compile(r"^(?:import|export)\b[^;\n]*?[\"'](\.[^\"']*)[\"'];?[ \t]*$", re.M)
EXTENSION = re.compile(r"(\.d)?\.tsx?$")


def sources(directory):
    return sorted(path for path in directory.rglob("*") if path.suffix in (".ts", ".tsx") and path.is_file() and "node_modules" not in path.parts)


def source_state(directory):
    return {path.relative_to(directory): path.read_bytes() for path in sources(directory)}


def read(path):
    return path.read_bytes().decode("utf8", "replace")


def module(source, target):
    """How a file names another one in an import."""
    name = EXTENSION.sub("", os.path.relpath(target, source.parent))
    return name if name.startswith(".") else "./" + name


def rewrite(project, old, new):
    """Changes the imports of a file by its name. An import of None goes away."""
    for path in sources(project):
        text = read(path)

        def replaced(match):
            if match[1].rsplit("/", 1)[-1] != old:
                return match[0]
            return "" if new is None else match[0].replace(match[1], match[1][: -len(old)] + new)

        changed = IMPORT.sub(replaced, text)
        if changed != text:
            path.write_text(changed)


def destination(path, stem):
    """Keep earlier edits, including a previous copy with the same random name."""
    extension = EXTENSION.search(path.name)[0]
    target = path.with_name(stem + extension)
    number = 0
    while os.path.lexists(target):
        number += 1
        target = path.with_name(f"{stem}_{number}{extension}")
    return target


def edit(project, programs, choose):
    """Makes one change and says which."""
    files = sources(project)
    kind = choose.choice(["copy", "remove", "rename", "reorder", "import", "export", "drop", "foreign"])
    path, other = choose.choice(files), choose.choice(files)
    text = read(path)
    imports = list(IMPORT.finditer(text))
    name = EXTENSION.sub("", path.name)
    if kind in ("copy", "foreign"):
        new = destination(path, f"new{choose.randrange(100)}")
        shutil.copy(path if kind == "copy" else choose.choice(sources(choose.choice(programs)) or [path]), new)
        what = choose.choice(["* as added from ", "{ a as added } from ", "", None])
        if what is not None:
            other.write_text(f"import {what}'{module(other, new)}';\n" + read(other))
    elif kind == "remove" and len(files) > 1:
        path.unlink()
        if choose.random() < 0.8:
            rewrite(project, name, None)
    elif kind == "rename":
        new = destination(path, "renamed_" + name)
        path.rename(new)
        rewrite(project, name, EXTENSION.sub("", new.name))
    elif kind == "reorder" and len(imports) > 1:
        first, second = sorted(choose.sample(imports, 2), key=lambda match: match.start())
        path.write_text(text[: first.start()] + second[0] + text[first.end() : second.start()] + first[0] + text[second.end() :])
    elif kind == "import":
        path.write_text(f"import '{module(path, other)}';\n" + text)
    elif kind == "export":
        path.write_text(f"export * from '{module(path, other)}';\n" + text)
    elif kind == "drop" and imports:
        gone = choose.choice(imports)
        path.write_text(text[: gone.start()] + text[gone.end() :])
    return f"{kind} {path.name}"


def restore(project, original):
    for path in list(project.rglob("*")):
        if path.is_file() and not (original / path.relative_to(project)).exists():
            path.unlink()
    for path in original.rglob("*"):
        copy = project / path.relative_to(original)
        if path.is_file() and (not copy.exists() or copy.read_bytes() != path.read_bytes()):
            shutil.copy(path, copy)


def check(program, options, choose, counts):
    with TemporaryDirectory(prefix="files", ignore_cleanup_errors=True) as scratch:
        scratch = Path(scratch).resolve()
        project, original, cache = scratch / "project", scratch / "original", scratch / "cache"
        shutil.copytree(program, project, symlinks=True)
        # Detach editable files from their sources, as in check_edits.
        for path in [*sources(project), project / "tsconfig.json"]:
            if path.is_symlink():
                data = path.read_bytes()
                path.unlink()
                path.write_bytes(data)
        if choose.random() < 0.7:
            # Without a list of files, one belongs to the project once it is there.
            try:
                config = json.loads((project / "tsconfig.json").read_text())
                config.pop("files", None)
                (project / "tsconfig.json").write_text(json.dumps(config))
            except ValueError:
                pass
        initial = subprocess.run([options.build / "ts-goose", "--check-cache", cache, *ARGUMENTS],
                                 cwd=project, capture_output=True, timeout=300)
        if initial.returncode not in (0, 1, 2):
            raise RuntimeError(f"{program}: cache setup exit {initial.returncode}, stderr={initial.stderr[:400]!r}")
        image, reason = wait_image(cache, 120)
        if image is None:
            if reason.startswith("timeout"):
                raise TimeoutError(f"{program}: {reason}")
            counts["no image"] += 1
            return
        shutil.copytree(project, original, symlinks=True)
        before = source_state(original)
        for _ in range(options.edits):
            edits = [edit(project, options.programs, choose) for _ in range(choose.choice([1, 1, 2, 3]))]
            # A removal of the only source does nothing. Several edits can
            # also cancel each other. Still compare the reply in either case.
            prefix = "unchanged " if source_state(project) == before else ""
            command = [image, *GRANTS, "--check-cache", cache, "--check-image", str(image)[: -len(".warm")], *ARGUMENTS]
            answer = subprocess.run(command, cwd=project, capture_output=True, timeout=300)
            if answer.returncode in (123, 124):
                counts[prefix + ("full fallback" if answer.returncode == 123 else "refused")] += 1
            else:
                full = subprocess.run([options.reference / "ts-goose", *ARGUMENTS], cwd=project, capture_output=True, timeout=300)
                if full.returncode not in (0, 1, 2):
                    raise RuntimeError(f"{program}: full check exit {full.returncode}, stderr={full.stderr[:400]!r}")
                if (answer.returncode - 100, answer.stdout, answer.stderr) == (full.returncode, full.stdout, full.stderr):
                    counts[prefix + "right"] += 1
                else:
                    counts["wrong"] += 1
                    print(f"{program}: {', '.join(edits)}\nfound {answer.returncode} {answer.stdout!r} {answer.stderr!r}"
                          f"\nexpected {full.returncode} {full.stdout!r} {full.stderr!r}", flush=True)
                    if options.keep:
                        options.keep.mkdir(parents=True, exist_ok=True)
                        saved = Path(mkdtemp(dir=options.keep, prefix=f"{program.name}-{options.seed}-"))
                        shutil.copytree(original, saved / "before", symlinks=True)
                        shutil.copytree(project, saved / "after", symlinks=True)
                        for label, run in (("warm", answer), ("full", full)):
                            (saved / f"{label}.stdout").write_bytes(run.stdout)
                            (saved / f"{label}.stderr").write_bytes(run.stderr)
                        print(f"saved {saved}", flush=True)
            restore(project, original)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("build", type=lambda text: Path(text).resolve())
    parser.add_argument("programs", nargs="+", type=lambda text: Path(text).resolve())
    parser.add_argument("--edits", type=int, default=8, help="for each program")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=1, help="how many independent copies to check at once")
    parser.add_argument("--seconds", type=float, default=60)
    parser.add_argument("--reference", type=lambda text: Path(text).resolve(), help="another build for the full checks")
    parser.add_argument("--keep", type=Path, help="where to save wrong answers")
    parser.add_argument("--report", type=Path, help="new JSONL file with the counts for each program")
    options = parser.parse_args()
    options.reference = options.reference or options.build
    options.programs = [path for path in options.programs if (path / "tsconfig.json").exists() and sources(path)]
    choose = random.Random(options.seed)
    counts = collections.Counter()
    end = time.monotonic() + options.seconds
    visited = 0

    def run(program):
        if time.monotonic() > end:
            return None
        # A missing image or a different job count must not change later edits.
        local = collections.Counter()
        check(program, options, random.Random(f"{options.seed} {program.name}"), local)
        return local

    programs = choose.sample(options.programs, len(options.programs))
    with (options.report.open("x") if options.report else nullcontext()) as report, ThreadPoolExecutor(options.jobs) as pool:
        for program, result in zip(programs, pool.map(run, programs), strict=True):
            if report:
                print(json.dumps(dict(program=str(program), seed=options.seed, counts=result)), file=report)
            if result is not None:
                counts.update(result)
                visited += 1
    print(f"visited {visited}/{len(options.programs)} eligible programs")
    print(dict(counts))
    # Require at least one direct answer after an actual change.
    return 1 if counts["wrong"] or not counts["right"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
