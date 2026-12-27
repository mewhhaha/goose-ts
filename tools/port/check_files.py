"""Adds, removes, renames and reorders files of small programs at random, and compares the image with a checker to a full check.

python3 -B tools/port/check_files.py BUILD PROGRAMS... [--edits N] [--seed N] [--seconds N] [--reference BUILD] [--keep DIRECTORY]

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
from pathlib import Path
from tempfile import TemporaryDirectory

from check_kept import settled
from check_warm import GRANTS

ARGUMENTS = ["-p", "tsconfig.json", "--noEmit", "--pretty", "false"]
IMPORT = re.compile(r"^(?:import|export)\b[^;\n]*?[\"'](\.[^\"']*)[\"'];?[ \t]*$", re.M)
EXTENSION = re.compile(r"(\.d)?\.tsx?$")


def sources(directory):
    return sorted(path for path in directory.rglob("*") if path.suffix in (".ts", ".tsx") and path.is_file() and "node_modules" not in path.parts)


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


def edit(project, programs, choose):
    """Makes one change and says which."""
    files = sources(project)
    kind = choose.choice(["copy", "remove", "rename", "reorder", "import", "export", "drop", "foreign"])
    path, other = choose.choice(files), choose.choice(files)
    text = read(path)
    imports = list(IMPORT.finditer(text))
    name = EXTENSION.sub("", path.name)
    if kind in ("copy", "foreign"):
        new = path.with_name(f"new{choose.randrange(100)}" + EXTENSION.search(path.name)[0])
        shutil.copy(path if kind == "copy" else choose.choice(sources(choose.choice(programs)) or [path]), new)
        what = choose.choice(["* as added from ", "{ a as added } from ", "", None])
        if what is not None:
            other.write_text(f"import {what}'{module(other, new)}';\n" + read(other))
    elif kind == "remove" and len(files) > 1:
        path.unlink()
        if choose.random() < 0.8:
            rewrite(project, name, None)
    elif kind == "rename":
        path.rename(path.with_name("renamed_" + path.name))
        rewrite(project, name, "renamed_" + name)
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
        if choose.random() < 0.7:
            # Without a list of files, one belongs to the project once it is there.
            try:
                config = json.loads((project / "tsconfig.json").read_text())
                config.pop("files", None)
                (project / "tsconfig.json").write_text(json.dumps(config))
            except ValueError:
                pass
        subprocess.run([options.build / "ts-goose", "--check-cache", cache, *ARGUMENTS], cwd=project, capture_output=True)
        time.sleep(0.1)
        image = settled(cache)
        if not image:
            counts["no image"] += 1
            return
        shutil.copytree(project, original, symlinks=True)
        for _ in range(options.edits):
            edits = [edit(project, options.programs, choose) for _ in range(choose.choice([1, 1, 2, 3]))]
            command = [image, *GRANTS, "--check-cache", cache, "--check-image", str(image)[: -len(".warm")], *ARGUMENTS]
            answer = subprocess.run(command, cwd=project, capture_output=True, text=True)
            if answer.returncode in (123, 124):
                counts["refused"] += 1
            else:
                full = subprocess.run([options.reference / "ts-goose", *ARGUMENTS], cwd=project, capture_output=True, text=True)
                if (answer.returncode - 100, answer.stdout) == (full.returncode, full.stdout):
                    counts["right"] += 1
                elif full.returncode not in (0, 1, 2) or "panic" in full.stderr:
                    counts["crash of the full check"] += 1
                else:
                    counts["wrong"] += 1
                    print(f"{program}: {', '.join(edits)}\nfound {answer.returncode}\n{answer.stdout}{answer.stderr}expected {full.returncode}\n{full.stdout}")
                    if options.keep:
                        saved = options.keep / f"{program.name}-{options.seed}-{counts['wrong']}"
                        shutil.rmtree(saved, ignore_errors=True)
                        shutil.copytree(original, saved / "before", symlinks=True)
                        shutil.copytree(project, saved / "after", symlinks=True)
            restore(project, original)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("build", type=lambda text: Path(text).resolve())
    parser.add_argument("programs", nargs="+", type=lambda text: Path(text).resolve())
    parser.add_argument("--edits", type=int, default=8, help="for each program")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--seconds", type=float, default=60)
    parser.add_argument("--reference", type=lambda text: Path(text).resolve(), help="another build for the full checks")
    parser.add_argument("--keep", type=Path, help="where to save wrong answers")
    options = parser.parse_args()
    options.reference = options.reference or options.build
    options.programs = [path for path in options.programs if (path / "tsconfig.json").exists() and sources(path)]
    choose = random.Random(options.seed)
    counts = collections.Counter()
    end = time.monotonic() + options.seconds
    for program in choose.sample(options.programs, len(options.programs)):
        if time.monotonic() > end:
            break
        check(program, options, choose, counts)
    print(dict(counts))
    # A run without answers has shown nothing.
    return 1 if counts["wrong"] or not counts["right"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
